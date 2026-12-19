-- ROLLBACK for the "super_admin_access" and "reassign_clears_old_work_split" migrations (applied 19 Dec 2026).
-- Run this in the Supabase SQL editor ONLY if you want to remove the Super Admin level again.
-- It puts back the versions of each function from just before Super Admin was added,
-- then removes task_delete(), is_super_admin() and the is_super_admin column.
-- Run it as one script: it is wrapped in a transaction, so either everything is undone or nothing is.

begin;

-- 1. is_vh(): back to "Vertical Head only"
create or replace function public.is_vh() returns boolean language sql stable security definer set search_path to '' as $function$
  SELECT COALESCE((SELECT is_vertical_head FROM public.app_users WHERE auth_user_id = auth.uid() AND is_active LIMIT 1), FALSE) $function$;

-- 2. portal_profile(): same columns, without the Super Admin parts
create or replace function public.portal_profile()
 returns table(id integer, full_name text, role text, email text, manager_id integer, is_vertical_head boolean, is_portal_admin boolean, has_reports boolean)
 language sql stable security definer set search_path to '' as $function$
  SELECT u.id, u.full_name, u.role, u.email, u.manager_id, u.is_vertical_head,
         (u.is_vertical_head OR u.role = 'Admin'),
         EXISTS (SELECT 1 FROM public.app_users s WHERE s.manager_id = u.id AND s.is_active)
  FROM public.app_users u WHERE u.auth_user_id = auth.uid() AND u.is_active LIMIT 1 $function$;

-- 3. app_users_guard(): the version from migration "security_hardening_employee_guard"
create or replace function public.app_users_guard() returns trigger language plpgsql security definer set search_path to '' as $function$
begin
  if new.manager_id is not null then
    if new.manager_id = new.id then raise exception 'An employee cannot report to themselves'; end if;
    if exists (with recursive up as (select id, manager_id from public.app_users where id = new.manager_id
               union select a.id, a.manager_id from public.app_users a join up on a.id = up.manager_id)
               select 1 from up where id = new.id) then raise exception 'This change would create a circular reporting line'; end if;
  end if;
  if auth.uid() is not null then
    if tg_op = 'UPDATE' and old.auth_user_id = auth.uid() and (new.role is distinct from old.role or new.manager_id is distinct from old.manager_id
        or new.is_vertical_head is distinct from old.is_vertical_head or new.is_active is distinct from old.is_active) then
      raise exception 'You cannot change your own role, reporting manager or access';
    end if;
    if not public.is_vh() and (coalesce(new.is_vertical_head,false) or (tg_op = 'UPDATE' and coalesce(old.is_vertical_head,false))) then
      if tg_op = 'INSERT' or new.is_vertical_head is distinct from old.is_vertical_head or new.role is distinct from old.role
         or new.is_active is distinct from old.is_active or new.manager_id is distinct from old.manager_id or new.email is distinct from old.email then
        raise exception 'Only the Vertical Head can change Vertical Head access';
      end if;
    end if;
    if tg_op = 'UPDATE' and (old.auth_user_id is distinct from auth.uid()) and not public.is_vh()
       and (new.away_from is distinct from old.away_from or new.away_until is distinct from old.away_until
            or new.away_cover_id is distinct from old.away_cover_id or new.away_note is distinct from old.away_note) then
      raise exception 'Only the person themselves can set their away status';
    end if;
  end if;
  new.updated_at := now();
  return new;
end $function$;

-- 4. task_edit(): creator only, once only, not on closed tasks
create or replace function public.task_edit(p_id bigint, j jsonb) returns void language plpgsql security definer set search_path to '' as $function$
declare t public.tasks := public.task_get_for_update(p_id); me int := public.app_uid(); v_title text := trim(coalesce(j->>'title','')); v_desc text := nullif(trim(coalesce(j->>'description','')),'');
  v_due date := nullif(j->>'due_date','')::date; v_pr text := coalesce(nullif(j->>'priority',''), t.priority); ch text[] := '{}'; v_log bigint; v_name text;
begin
  if t.created_by <> me then raise exception 'Only the person who created this task can edit it'; end if;
  if t.edited_at is not null then raise exception 'This task has already been edited once'; end if;
  if t.status in ('Completed','Cancelled','Archived','Rejected','Pending Approval') then raise exception 'A % task cannot be edited', t.status; end if;
  if length(v_title) < 3 or length(v_title) > 200 then raise exception 'Write the task (3 to 200 characters)'; end if;
  if v_pr not in ('Low','Medium','High','Critical') then raise exception 'Invalid priority'; end if;
  if v_title is distinct from t.title then ch := ch || ('Title: ' || t.title || ' → ' || v_title); end if;
  if v_desc is distinct from t.description then ch := ch || 'Notes changed'::text; end if;
  if v_due is distinct from t.current_due then ch := ch || ('Due: ' || coalesce(to_char(t.current_due,'DD Mon'),'none') || ' → ' || coalesce(to_char(v_due,'DD Mon'),'none')); end if;
  if v_pr is distinct from t.priority then ch := ch || ('Priority: ' || public.pr_label(t.priority) || ' → ' || public.pr_label(v_pr)); end if;
  if array_length(ch,1) is null then raise exception 'Nothing was changed'; end if;
  update public.tasks set title = v_title, description = v_desc, current_due = v_due, priority = v_pr, edited_at = now(), edited_by = me, updated_at = now() where id = p_id;
  v_log := public.task_log(p_id, 'Edited', t.status, t.status, t.progress, t.progress, array_to_string(ch, '; '));
  if t.assigned_to <> me then
    select full_name into v_name from public.app_users where id = me;
    perform public.task_notify(t.assigned_to, p_id, 'updated', v_name || ' edited: ' || v_title, array_to_string(ch, '; '), 'edited:' || v_log);
  end if;
end $function$;

-- 5. task_reassign(): only rejected tasks, only by the assigner or a manager above
create or replace function public.task_reassign(p_id bigint, p_to integer, p_note text default null) returns void language plpgsql security definer set search_path to '' as $function$
declare t public.tasks := public.task_get_for_update(p_id); me int := public.app_uid(); v_log bigint; v_rev int; v_from text; v_to text;
begin
  if me is null then raise exception 'You are not on the team list'; end if;
  if t.status <> 'Rejected' then raise exception 'Only a rejected task can be given to someone else'; end if;
  if not (t.created_by = me or public.has_authority(t)) then raise exception 'Only the person who assigned it, or a manager above, can reassign this task'; end if;
  if not exists (select 1 from public.app_users where id = p_to and is_active) then raise exception 'Choose an active employee'; end if;
  if p_to <> me and not public.can_manage_user(p_to) and not t.cross_functional then raise exception 'You can only assign tasks to people in your reporting line'; end if;
  if p_to = t.assigned_to then raise exception 'This person has just rejected the task. Choose someone else.'; end if;
  v_rev := case when p_to = me then coalesce((select manager_id from public.app_users where id = me), me)
                else coalesce((select manager_id from public.app_users where id = p_to), me) end;
  select full_name into v_from from public.app_users where id = t.assigned_to;
  select full_name into v_to from public.app_users where id = p_to;
  update public.tasks set assigned_to = p_to, reviewer_id = v_rev, status = 'Accepted', accepted_at = now(), progress = 0, updated_at = now() where id = p_id;
  v_log := public.task_log(p_id, 'Reassigned', t.status, 'Accepted', t.progress, 0::smallint,
             'From ' || coalesce(v_from,'nobody') || ' to ' || v_to || coalesce('. ' || nullif(trim(p_note), ''), ''));
  if p_to <> me then
    perform public.task_notify(p_to, p_id, 'assigned', 'New task assigned: ' || t.title,
      coalesce(nullif(trim(p_note), '') || '. ', '') || 'It is on your list now; reject it with a reason if you cannot take it.', 'assigned:' || p_id || ':' || v_log);
  end if;
end $function$;

-- 6. block_delete(): no way through at all
create or replace function public.block_delete() returns trigger language plpgsql set search_path to '' as $function$
BEGIN
  RAISE EXCEPTION 'Rows in % cannot be deleted. Set is_deleted = true instead.', TG_TABLE_NAME;
END $function$;

-- 7. remove the new pieces (functions first, then the column they used)
drop function if exists public.task_delete(bigint, text);
drop function if exists public.is_super_admin();
alter table public.app_users drop column if exists is_super_admin;

commit;
