-- =====================================================================
-- SleepHealth Solutions Management Portal
-- Phase 1 (hierarchy, roles, permissions) + Phase 2 (core task management)
-- Run AFTER database_setup.sql. Non-destructive: only adds tables, columns and functions.
-- All task changes go through the functions below; the website cannot write
-- task tables directly, so every rule is enforced by the database.
-- =====================================================================

-- ---------- Phase 1: employee hierarchy ---------------------------------
ALTER TABLE public.app_users ADD COLUMN IF NOT EXISTS manager_id INT REFERENCES public.app_users(id);
ALTER TABLE public.app_users ADD COLUMN IF NOT EXISTS designation TEXT;
ALTER TABLE public.app_users ADD COLUMN IF NOT EXISTS is_vertical_head BOOLEAN NOT NULL DEFAULT FALSE;
ALTER TABLE public.app_users ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ NOT NULL DEFAULT now();
CREATE INDEX IF NOT EXISTS app_users_manager_idx ON public.app_users (manager_id);
CREATE UNIQUE INDEX IF NOT EXISTS app_users_one_vertical_head ON public.app_users ((TRUE)) WHERE is_vertical_head AND is_active;

CREATE TABLE public.app_settings (key TEXT PRIMARY KEY, value JSONB NOT NULL, updated_at TIMESTAMPTZ NOT NULL DEFAULT now());
INSERT INTO public.app_settings (key, value) VALUES
  ('vertical_head_self_approval', 'true'),
  ('acceptance_reminder_hours', '24');

CREATE TABLE public.audit_log (
  id BIGSERIAL PRIMARY KEY,
  at TIMESTAMPTZ NOT NULL DEFAULT now(),
  user_id INT REFERENCES public.app_users(id),
  action TEXT NOT NULL,
  entity TEXT NOT NULL,
  entity_id TEXT NOT NULL,
  old_value JSONB, new_value JSONB, reason TEXT);
CREATE INDEX audit_log_entity_idx ON public.audit_log (entity, entity_id);
CREATE INDEX audit_log_user_idx ON public.audit_log (user_id);

CREATE FUNCTION public.is_vh() RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT COALESCE((SELECT is_vertical_head FROM public.app_users WHERE auth_user_id = auth.uid() AND is_active LIMIT 1), FALSE) $$;
CREATE FUNCTION public.is_portal_admin() RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT public.is_vh() OR public.app_role() = 'Admin' $$;

-- All direct and indirect reports of an employee (UNION stops at any loop)
CREATE FUNCTION public.subordinate_ids(p_user INT) RETURNS SETOF INT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  WITH RECURSIVE d AS (
    SELECT id FROM public.app_users WHERE manager_id = p_user
    UNION
    SELECT a.id FROM public.app_users a JOIN d ON a.manager_id = d.id)
  SELECT id FROM d $$;

CREATE FUNCTION public.can_manage_user(p_target INT) RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT public.is_vh() OR p_target IN (SELECT public.subordinate_ids(public.app_uid())) $$;

-- Prevent circular reporting and self-changes of authority; audit every change
CREATE FUNCTION public.app_users_guard() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NEW.manager_id IS NOT NULL THEN
    IF NEW.manager_id = NEW.id THEN RAISE EXCEPTION 'An employee cannot report to themselves'; END IF;
    IF EXISTS (WITH RECURSIVE up AS (
                 SELECT id, manager_id FROM public.app_users WHERE id = NEW.manager_id
                 UNION SELECT a.id, a.manager_id FROM public.app_users a JOIN up ON a.id = up.manager_id)
               SELECT 1 FROM up WHERE id = NEW.id) THEN
      RAISE EXCEPTION 'This change would create a circular reporting line';
    END IF;
  END IF;
  IF TG_OP = 'UPDATE' AND auth.uid() IS NOT NULL AND OLD.auth_user_id = auth.uid()
     AND (NEW.role IS DISTINCT FROM OLD.role OR NEW.manager_id IS DISTINCT FROM OLD.manager_id
          OR NEW.is_vertical_head IS DISTINCT FROM OLD.is_vertical_head OR NEW.is_active IS DISTINCT FROM OLD.is_active) THEN
    RAISE EXCEPTION 'You cannot change your own role, reporting manager or access';
  END IF;
  NEW.updated_at := now();
  RETURN NEW;
END $$;
CREATE TRIGGER app_users_guard BEFORE INSERT OR UPDATE ON public.app_users FOR EACH ROW EXECUTE FUNCTION public.app_users_guard();

CREATE FUNCTION public.app_users_audit() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    INSERT INTO public.audit_log (user_id, action, entity, entity_id, new_value)
    VALUES (public.app_uid(), 'Employee added', 'employee', NEW.id::TEXT,
            jsonb_build_object('name', NEW.full_name, 'role', NEW.role, 'manager_id', NEW.manager_id, 'vertical_head', NEW.is_vertical_head));
  ELSIF (NEW.role, NEW.manager_id, NEW.is_vertical_head, NEW.is_active, NEW.email, NEW.full_name, NEW.designation)
        IS DISTINCT FROM (OLD.role, OLD.manager_id, OLD.is_vertical_head, OLD.is_active, OLD.email, OLD.full_name, OLD.designation) THEN
    INSERT INTO public.audit_log (user_id, action, entity, entity_id, old_value, new_value)
    VALUES (public.app_uid(), 'Employee changed', 'employee', NEW.id::TEXT,
      jsonb_build_object('name', OLD.full_name, 'email', OLD.email, 'role', OLD.role, 'manager_id', OLD.manager_id, 'vertical_head', OLD.is_vertical_head, 'active', OLD.is_active, 'designation', OLD.designation),
      jsonb_build_object('name', NEW.full_name, 'email', NEW.email, 'role', NEW.role, 'manager_id', NEW.manager_id, 'vertical_head', NEW.is_vertical_head, 'active', NEW.is_active, 'designation', NEW.designation));
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER app_users_audit AFTER INSERT OR UPDATE ON public.app_users FOR EACH ROW EXECUTE FUNCTION public.app_users_audit();

-- Profile with hierarchy flags (my_profile is kept unchanged: other security rules use it)
CREATE FUNCTION public.portal_profile() RETURNS TABLE (id INT, full_name TEXT, role TEXT, email TEXT, manager_id INT, is_vertical_head BOOLEAN, is_portal_admin BOOLEAN, has_reports BOOLEAN)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT u.id, u.full_name, u.role, u.email, u.manager_id, u.is_vertical_head, (u.is_vertical_head OR u.role = 'Admin'),
         EXISTS (SELECT 1 FROM public.app_users s WHERE s.manager_id = u.id AND s.is_active)
  FROM public.app_users u WHERE u.auth_user_id = auth.uid() AND u.is_active LIMIT 1 $$;

-- Add or edit an employee (portal admins only)
CREATE FUNCTION public.employee_save(j JSONB) RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id INT := NULLIF(j->>'id','')::INT; v_email TEXT := NULLIF(lower(trim(j->>'email')),'');
BEGIN
  IF NOT public.is_portal_admin() THEN RAISE EXCEPTION 'Only administrators can manage employees'; END IF;
  IF NULLIF(trim(j->>'full_name'),'') IS NULL THEN RAISE EXCEPTION 'Enter the employee name'; END IF;
  IF v_email IS NOT NULL AND v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'Enter a valid email'; END IF;
  IF COALESCE(j->>'role','Viewer') NOT IN ('Admin','Engineer','Viewer') THEN RAISE EXCEPTION 'Invalid service role'; END IF;
  IF COALESCE((j->>'is_vertical_head')::BOOLEAN, FALSE) AND NOT public.is_vh() AND
     EXISTS (SELECT 1 FROM public.app_users WHERE is_vertical_head AND is_active AND id IS DISTINCT FROM v_id) THEN
    RAISE EXCEPTION 'Only the current Vertical Head can hand over that role';
  END IF;
  IF v_id IS NULL THEN
    INSERT INTO public.app_users (full_name, email, role, manager_id, designation, is_vertical_head, is_active)
    VALUES (trim(j->>'full_name'), v_email, COALESCE(j->>'role','Viewer'), NULLIF(j->>'manager_id','')::INT,
            NULLIF(trim(j->>'designation'),''), COALESCE((j->>'is_vertical_head')::BOOLEAN, FALSE), COALESCE((j->>'is_active')::BOOLEAN, TRUE))
    RETURNING id INTO v_id;
  ELSE
    UPDATE public.app_users SET full_name = trim(j->>'full_name'), email = v_email, role = COALESCE(j->>'role', role),
      manager_id = NULLIF(j->>'manager_id','')::INT, designation = NULLIF(trim(j->>'designation'),''),
      is_vertical_head = COALESCE((j->>'is_vertical_head')::BOOLEAN, is_vertical_head), is_active = COALESCE((j->>'is_active')::BOOLEAN, is_active)
    WHERE id = v_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Employee not found'; END IF;
  END IF;
  IF v_email IS NOT NULL THEN
    UPDATE public.app_users SET auth_user_id = (SELECT id FROM auth.users WHERE lower(email) = v_email LIMIT 1)
    WHERE id = v_id AND auth_user_id IS NULL;
  END IF;
  RETURN v_id;
END $$;

-- ---------- Functional categories (configurable) -----------------------
CREATE TABLE public.task_categories (
  id SERIAL PRIMARY KEY,
  name TEXT NOT NULL,
  parent_id INT REFERENCES public.task_categories(id),
  owner_id INT REFERENCES public.app_users(id),
  sort_order INT NOT NULL DEFAULT 0,
  is_active BOOLEAN NOT NULL DEFAULT TRUE);
CREATE UNIQUE INDEX task_categories_name_uq ON public.task_categories (COALESCE(parent_id, 0), name);
CREATE INDEX task_categories_parent_idx ON public.task_categories (parent_id);
CREATE INDEX task_categories_owner_idx ON public.task_categories (owner_id);

-- ---------- Phase 2: tasks ---------------------------------------------
CREATE SEQUENCE public.task_no_seq;
CREATE TABLE public.tasks (
  id BIGSERIAL PRIMARY KEY,
  task_no TEXT NOT NULL UNIQUE,
  title TEXT NOT NULL CHECK (length(trim(title)) BETWEEN 3 AND 200),
  description TEXT CHECK (length(description) <= 8000),
  source TEXT NOT NULL DEFAULT 'Self' CHECK (source IN ('Self','Manager','Vertical Head','Delegated','Service ticket','Customer complaint',
    'BRM meeting','SRM meeting','Other meeting','Documentation','Product development','Project','Cross-functional request','Recurring')),
  category_id INT REFERENCES public.task_categories(id),
  product_id INT REFERENCES public.products(id),
  related_ticket TEXT REFERENCES public.issues(ticket_no),
  parent_task_id BIGINT REFERENCES public.tasks(id),
  assigned_to INT NOT NULL CONSTRAINT tasks_assigned_to_fkey REFERENCES public.app_users(id),
  created_by INT NOT NULL CONSTRAINT tasks_created_by_fkey REFERENCES public.app_users(id),
  reviewer_id INT CONSTRAINT tasks_reviewer_id_fkey REFERENCES public.app_users(id),
  priority TEXT NOT NULL DEFAULT 'Medium' CHECK (priority IN ('Low','Medium','High','Critical')),
  status TEXT NOT NULL CHECK (status IN ('Draft','Awaiting Acceptance','Accepted','In Progress','Blocked','On Hold',
    'Pending Approval','Rework Required','Completed','Cancelled','Archived')),
  progress SMALLINT NOT NULL DEFAULT 0 CHECK (progress BETWEEN 0 AND 100),
  start_date DATE, original_due DATE, current_due DATE,
  deliverables TEXT, acceptance_criteria TEXT,
  is_self_created BOOLEAN NOT NULL DEFAULT FALSE,
  concern_open BOOLEAN NOT NULL DEFAULT FALSE,
  accepted_at TIMESTAMPTZ, submitted_at TIMESTAMPTZ,
  actual_completion_date DATE, completion_remarks TEXT,
  approved_at TIMESTAMPTZ, approved_by INT CONSTRAINT tasks_approved_by_fkey REFERENCES public.app_users(id), approval_remarks TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (original_due IS NULL OR start_date IS NULL OR original_due >= start_date));
CREATE INDEX tasks_assigned_idx ON public.tasks (assigned_to);
CREATE INDEX tasks_created_by_idx ON public.tasks (created_by);
CREATE INDEX tasks_reviewer_idx ON public.tasks (reviewer_id);
CREATE INDEX tasks_approved_by_idx ON public.tasks (approved_by);
CREATE INDEX tasks_status_idx ON public.tasks (status);
CREATE INDEX tasks_due_idx ON public.tasks (current_due);
CREATE INDEX tasks_category_idx ON public.tasks (category_id);
CREATE INDEX tasks_product_idx ON public.tasks (product_id);
CREATE INDEX tasks_ticket_idx ON public.tasks (related_ticket);
CREATE INDEX tasks_parent_idx ON public.tasks (parent_task_id);

-- Progress, status and action history (append-only)
CREATE TABLE public.task_updates (
  id BIGSERIAL PRIMARY KEY,
  task_id BIGINT NOT NULL REFERENCES public.tasks(id),
  user_id INT REFERENCES public.app_users(id),
  at TIMESTAMPTZ NOT NULL DEFAULT now(),
  action TEXT NOT NULL,
  old_status TEXT, new_status TEXT,
  old_progress SMALLINT, new_progress SMALLINT,
  remarks TEXT, details JSONB);
CREATE INDEX task_updates_task_idx ON public.task_updates (task_id, at);
CREATE INDEX task_updates_user_idx ON public.task_updates (user_id);

-- Task discussion (append-only)
CREATE TABLE public.task_comments (
  id BIGSERIAL PRIMARY KEY,
  task_id BIGINT NOT NULL REFERENCES public.tasks(id),
  user_id INT NOT NULL REFERENCES public.app_users(id),
  at TIMESTAMPTZ NOT NULL DEFAULT now(),
  kind TEXT NOT NULL DEFAULT 'Comment' CHECK (kind IN ('Comment','Progress update','Clarification','Delay explanation','Workload concern',
    'Technical concern','Manager instruction','Reply')),
  body TEXT NOT NULL CHECK (length(trim(body)) BETWEEN 1 AND 4000));
CREATE INDEX task_comments_task_idx ON public.task_comments (task_id, at);
CREATE INDEX task_comments_user_idx ON public.task_comments (user_id);

-- In-app notifications (dedupe_key prevents duplicates)
CREATE TABLE public.notifications (
  id BIGSERIAL PRIMARY KEY,
  user_id INT NOT NULL REFERENCES public.app_users(id),
  task_id BIGINT REFERENCES public.tasks(id),
  kind TEXT NOT NULL,
  title TEXT NOT NULL,
  body TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  read_at TIMESTAMPTZ,
  dedupe_key TEXT NOT NULL,
  UNIQUE (user_id, dedupe_key));
CREATE INDEX notifications_user_idx ON public.notifications (user_id, read_at, created_at DESC);
CREATE INDEX notifications_task_idx ON public.notifications (task_id);

CREATE TRIGGER task_updates_no_delete BEFORE DELETE ON public.task_updates FOR EACH ROW EXECUTE FUNCTION public.block_delete();
CREATE TRIGGER task_updates_append_only BEFORE UPDATE ON public.task_updates FOR EACH ROW EXECUTE FUNCTION public.block_update();
CREATE TRIGGER task_comments_no_delete BEFORE DELETE ON public.task_comments FOR EACH ROW EXECUTE FUNCTION public.block_delete();
CREATE TRIGGER task_comments_append_only BEFORE UPDATE ON public.task_comments FOR EACH ROW EXECUTE FUNCTION public.block_update();
CREATE TRIGGER tasks_no_delete BEFORE DELETE ON public.tasks FOR EACH ROW EXECUTE FUNCTION public.block_delete();
CREATE TRIGGER audit_no_delete BEFORE DELETE ON public.audit_log FOR EACH ROW EXECUTE FUNCTION public.block_delete();
CREATE TRIGGER audit_append_only BEFORE UPDATE ON public.audit_log FOR EACH ROW EXECUTE FUNCTION public.block_update();

-- Who may see a task: people on it, their reporting line above, the Vertical Head
CREATE FUNCTION public.can_view_task(p_task BIGINT) RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT public.app_uid() IS NOT NULL AND (public.is_vh() OR EXISTS (
    SELECT 1 FROM public.tasks t WHERE t.id = p_task AND (
      t.assigned_to = public.app_uid() OR t.created_by = public.app_uid() OR t.reviewer_id = public.app_uid()
      OR t.assigned_to IN (SELECT public.subordinate_ids(public.app_uid()))))) $$;

-- ---------- Internal helpers -------------------------------------------
CREATE FUNCTION public.task_notify(p_user INT, p_task BIGINT, p_kind TEXT, p_title TEXT, p_body TEXT, p_key TEXT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF p_user IS NULL OR p_user = public.app_uid() THEN RETURN; END IF;
  INSERT INTO public.notifications (user_id, task_id, kind, title, body, dedupe_key)
  VALUES (p_user, p_task, p_kind, p_title, p_body, p_key) ON CONFLICT (user_id, dedupe_key) DO NOTHING;
END $$;

CREATE FUNCTION public.task_log(p_task BIGINT, p_action TEXT, p_old_status TEXT, p_new_status TEXT, p_old_prog SMALLINT, p_new_prog SMALLINT, p_remarks TEXT, p_details JSONB DEFAULT NULL)
RETURNS BIGINT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v BIGINT;
BEGIN
  INSERT INTO public.task_updates (task_id, user_id, action, old_status, new_status, old_progress, new_progress, remarks, details)
  VALUES (p_task, public.app_uid(), p_action, p_old_status, p_new_status, p_old_prog, p_new_prog, NULLIF(trim(p_remarks),''), p_details)
  RETURNING id INTO v;
  RETURN v;
END $$;

CREATE FUNCTION public.task_get_for_update(p_id BIGINT) RETURNS public.tasks LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t public.tasks;
BEGIN
  IF public.app_uid() IS NULL THEN RAISE EXCEPTION 'You are not on the team list'; END IF;
  SELECT * INTO t FROM public.tasks WHERE id = p_id FOR UPDATE;
  IF NOT FOUND OR NOT public.can_view_task(p_id) THEN RAISE EXCEPTION 'Task not found'; END IF;
  RETURN t;
END $$;

-- Has authority over the assignee (reporting line above, or Vertical Head)
CREATE FUNCTION public.has_authority(t public.tasks) RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT public.is_vh() OR t.assigned_to IN (SELECT public.subordinate_ids(public.app_uid())) $$;

-- ---------- Task actions (the only way to change tasks) ----------------
CREATE FUNCTION public.assignable_users() RETURNS TABLE (id INT, full_name TEXT, designation TEXT, manager_id INT, is_self BOOLEAN)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT u.id, u.full_name, u.designation, u.manager_id, u.id = public.app_uid()
  FROM public.app_users u
  WHERE u.is_active AND public.app_uid() IS NOT NULL
    AND (public.is_vh() OR u.id = public.app_uid() OR u.id IN (SELECT public.subordinate_ids(public.app_uid())))
  ORDER BY (u.id <> public.app_uid()), u.full_name $$;

CREATE FUNCTION public.task_create(j JSONB) RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  me INT := public.app_uid(); v_assignee INT; v_mgr INT; v_my_mgr INT; v_self BOOLEAN; v_done BOOLEAN;
  v_reviewer INT; v_source TEXT; v_status TEXT; v_no TEXT; v_id BIGINT; v_title TEXT := trim(j->>'title');
  v_due DATE := NULLIF(j->>'due_date','')::DATE; v_start DATE := NULLIF(j->>'start_date','')::DATE;
  v_ticket TEXT := NULLIF(j->>'related_ticket',''); v_cdate DATE := NULLIF(j->>'completion_date','')::DATE;
BEGIN
  IF me IS NULL THEN RAISE EXCEPTION 'You are not on the team list'; END IF;
  IF v_title IS NULL OR length(v_title) < 3 THEN RAISE EXCEPTION 'Enter a task title (at least 3 characters)'; END IF;
  v_assignee := COALESCE(NULLIF(j->>'assigned_to','')::INT, me);
  IF NOT EXISTS (SELECT 1 FROM public.app_users WHERE id = v_assignee AND is_active) THEN RAISE EXCEPTION 'Choose an active employee'; END IF;
  v_self := v_assignee = me;
  IF NOT v_self AND NOT public.can_manage_user(v_assignee) THEN
    RAISE EXCEPTION 'You can only assign tasks to people in your reporting line';
  END IF;
  v_done := COALESCE((j->>'completed')::BOOLEAN, FALSE);
  IF v_done AND NOT v_self THEN RAISE EXCEPTION 'Only your own work can be recorded as already completed'; END IF;
  IF v_done AND (v_cdate IS NULL OR v_cdate > (now() AT TIME ZONE 'Asia/Kolkata')::DATE) THEN RAISE EXCEPTION 'Enter the actual completion date (today or earlier)'; END IF;
  IF v_done AND NULLIF(trim(j->>'completion_remarks'),'') IS NULL THEN RAISE EXCEPTION 'Describe the work performed'; END IF;
  IF v_due IS NOT NULL AND v_start IS NOT NULL AND v_due < v_start THEN RAISE EXCEPTION 'Due date cannot be before the start date'; END IF;
  IF v_ticket IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.issues WHERE ticket_no = v_ticket) THEN RAISE EXCEPTION 'Service ticket % not found', v_ticket; END IF;

  SELECT manager_id INTO v_mgr FROM public.app_users WHERE id = v_assignee;
  SELECT manager_id INTO v_my_mgr FROM public.app_users WHERE id = me;
  v_source := CASE WHEN v_ticket IS NOT NULL THEN 'Service ticket' WHEN v_self THEN 'Self' WHEN public.is_vh() THEN 'Vertical Head' ELSE 'Manager' END;
  IF v_self THEN
    v_reviewer := COALESCE(v_my_mgr, CASE WHEN public.is_vh() THEN me END);
  ELSIF public.is_vh() AND COALESCE((j->>'vh_final_approval')::BOOLEAN, FALSE) THEN
    v_reviewer := me;
  ELSE
    v_reviewer := COALESCE(v_mgr, me);
  END IF;
  v_status := CASE WHEN v_done THEN 'Pending Approval' WHEN v_self THEN 'Accepted' ELSE 'Awaiting Acceptance' END;
  v_no := 'TSK-' || to_char(now() AT TIME ZONE 'Asia/Kolkata', 'YYMM') || '-' || lpad(nextval('public.task_no_seq')::TEXT, 4, '0');

  INSERT INTO public.tasks (task_no, title, description, source, category_id, product_id, related_ticket, assigned_to, created_by, reviewer_id,
    priority, status, progress, start_date, original_due, current_due, deliverables, acceptance_criteria, is_self_created,
    accepted_at, submitted_at, actual_completion_date, completion_remarks)
  VALUES (v_no, v_title, NULLIF(trim(j->>'description'),''), v_source, NULLIF(j->>'category_id','')::INT, NULLIF(j->>'product_id','')::INT, v_ticket,
    v_assignee, me, v_reviewer, COALESCE(NULLIF(j->>'priority',''),'Medium'), v_status, CASE WHEN v_done THEN 100 ELSE 0 END,
    v_start, v_due, v_due, NULLIF(trim(j->>'deliverables'),''), NULLIF(trim(j->>'acceptance_criteria'),''), v_self,
    CASE WHEN v_self THEN now() END, CASE WHEN v_done THEN now() END, CASE WHEN v_done THEN v_cdate END,
    CASE WHEN v_done THEN trim(j->>'completion_remarks') END)
  RETURNING id INTO v_id;

  PERFORM public.task_log(v_id, CASE WHEN v_done THEN 'Recorded completed work' ELSE 'Created' END, NULL, v_status, NULL,
    CASE WHEN v_done THEN 100 ELSE 0 END::SMALLINT, CASE WHEN v_done THEN trim(j->>'completion_remarks') END);

  IF NOT v_self THEN
    PERFORM public.task_notify(v_assignee, v_id, 'assigned', 'New task assigned: ' || v_title,
      'Priority ' || COALESCE(NULLIF(j->>'priority',''),'Medium') || COALESCE(', due ' || to_char(v_due,'DD Mon YYYY'), ''), 'assigned:' || v_id);
    IF public.is_vh() AND v_mgr IS NOT NULL AND v_mgr <> me THEN
      PERFORM public.task_notify(v_mgr, v_id, 'team_assigned', 'Task assigned to your team member: ' || v_title, NULL, 'team_assigned:' || v_id);
    END IF;
  ELSIF v_done THEN
    PERFORM public.task_notify(v_reviewer, v_id, 'approval', 'Completed work submitted for approval: ' || v_title, NULL, 'submitted:' || v_id || ':1');
  ELSE
    PERFORM public.task_notify(v_reviewer, v_id, 'self_task', 'Self-created task recorded: ' || v_title, NULL, 'self:' || v_id);
  END IF;
  RETURN v_no;
END $$;

CREATE FUNCTION public.task_accept(p_id BIGINT) RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t public.tasks := public.task_get_for_update(p_id);
BEGIN
  IF t.assigned_to <> public.app_uid() THEN RAISE EXCEPTION 'Only the assigned employee can accept this task'; END IF;
  IF t.status <> 'Awaiting Acceptance' THEN RAISE EXCEPTION 'This task is not waiting for acceptance'; END IF;
  UPDATE public.tasks SET status = 'Accepted', accepted_at = now(), updated_at = now() WHERE id = p_id;
  PERFORM public.task_log(p_id, 'Accepted', t.status, 'Accepted', t.progress, t.progress, NULL);
  PERFORM public.task_notify(t.created_by, p_id, 'accepted', 'Task accepted: ' || t.title, NULL, 'accepted:' || p_id);
END $$;

CREATE FUNCTION public.task_raise_concern(p_id BIGINT, p_reason TEXT, p_remarks TEXT) RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t public.tasks := public.task_get_for_update(p_id); v_mgr INT; v_log BIGINT;
BEGIN
  IF t.assigned_to <> public.app_uid() THEN RAISE EXCEPTION 'Only the assigned employee can raise a concern'; END IF;
  IF t.status IN ('Completed','Cancelled','Archived') THEN RAISE EXCEPTION 'This task is closed'; END IF;
  IF p_reason NOT IN ('High workload','Deadline not feasible','Other high-priority task','Skills or resources needed','Requirement unclear','Other') THEN RAISE EXCEPTION 'Choose a reason'; END IF;
  IF NULLIF(trim(p_remarks),'') IS NULL THEN RAISE EXCEPTION 'Explain the concern'; END IF;
  UPDATE public.tasks SET concern_open = TRUE, updated_at = now() WHERE id = p_id;
  v_log := public.task_log(p_id, 'Concern raised', t.status, t.status, t.progress, t.progress, p_reason || ': ' || trim(p_remarks));
  SELECT manager_id INTO v_mgr FROM public.app_users WHERE id = t.assigned_to;
  PERFORM public.task_notify(t.created_by, p_id, 'concern', 'Concern raised on: ' || t.title, p_reason, 'concern:' || v_log);
  PERFORM public.task_notify(v_mgr, p_id, 'concern', 'Concern raised on: ' || t.title, p_reason, 'concern:' || v_log);
END $$;

CREATE FUNCTION public.task_resolve_concern(p_id BIGINT, p_remarks TEXT, p_new_due DATE DEFAULT NULL, p_new_priority TEXT DEFAULT NULL)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t public.tasks := public.task_get_for_update(p_id); v_log BIGINT;
BEGIN
  IF NOT (public.has_authority(t) OR (t.created_by = public.app_uid() AND t.assigned_to <> public.app_uid())) THEN
    RAISE EXCEPTION 'Only the task creator or the employee''s managers can resolve this concern';
  END IF;
  IF NOT t.concern_open THEN RAISE EXCEPTION 'There is no open concern on this task'; END IF;
  IF NULLIF(trim(p_remarks),'') IS NULL THEN RAISE EXCEPTION 'Write a reply to the concern'; END IF;
  IF p_new_priority IS NOT NULL AND p_new_priority NOT IN ('Low','Medium','High','Critical') THEN RAISE EXCEPTION 'Invalid priority'; END IF;
  UPDATE public.tasks SET concern_open = FALSE, current_due = COALESCE(p_new_due, current_due),
    priority = COALESCE(p_new_priority, priority), updated_at = now() WHERE id = p_id;
  v_log := public.task_log(p_id, 'Concern resolved', t.status, t.status, t.progress, t.progress, p_remarks,
    jsonb_build_object('old_due', t.current_due, 'new_due', COALESCE(p_new_due, t.current_due), 'old_priority', t.priority, 'new_priority', COALESCE(p_new_priority, t.priority)));
  PERFORM public.task_notify(t.assigned_to, p_id, 'concern_resolved', 'Your concern was answered: ' || t.title, p_remarks, 'concern_resolved:' || v_log);
END $$;

CREATE FUNCTION public.task_progress(p_id BIGINT, p_progress INT, p_status TEXT, p_remarks TEXT) RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t public.tasks := public.task_get_for_update(p_id); v_new TEXT; v_log BIGINT;
BEGIN
  IF t.assigned_to <> public.app_uid() THEN RAISE EXCEPTION 'Only the assigned employee can update progress'; END IF;
  IF t.status = 'Awaiting Acceptance' THEN RAISE EXCEPTION 'Accept the task first'; END IF;
  IF t.status NOT IN ('Accepted','In Progress','Blocked','On Hold','Rework Required') THEN RAISE EXCEPTION 'Progress cannot be updated while the task is %', t.status; END IF;
  IF p_progress IS NULL OR p_progress < 0 OR p_progress > 100 THEN RAISE EXCEPTION 'Progress must be between 0 and 100'; END IF;
  v_new := COALESCE(NULLIF(p_status,''), CASE WHEN t.status IN ('Accepted','Rework Required') THEN 'In Progress' ELSE t.status END);
  IF NOT ((t.status, v_new) IN (('Accepted','In Progress'),('Rework Required','In Progress'),('In Progress','In Progress'),('In Progress','Blocked'),
      ('In Progress','On Hold'),('Blocked','In Progress'),('Blocked','Blocked'),('On Hold','In Progress'),('On Hold','On Hold'))) THEN
    RAISE EXCEPTION 'A task cannot move from % to %', t.status, v_new;
  END IF;
  IF v_new IN ('Blocked','On Hold') AND NULLIF(trim(p_remarks),'') IS NULL THEN RAISE EXCEPTION 'Explain why the task is %', lower(v_new); END IF;
  UPDATE public.tasks SET progress = p_progress, status = v_new, updated_at = now() WHERE id = p_id;
  v_log := public.task_log(p_id, 'Progress update', t.status, v_new, t.progress, p_progress::SMALLINT, p_remarks);
  IF v_new = 'Blocked' AND t.status <> 'Blocked' THEN
    PERFORM public.task_notify(t.reviewer_id, p_id, 'blocked', 'Task blocked: ' || t.title, p_remarks, 'blocked:' || v_log);
    PERFORM public.task_notify(t.created_by, p_id, 'blocked', 'Task blocked: ' || t.title, p_remarks, 'blocked:' || v_log);
  END IF;
END $$;

CREATE FUNCTION public.task_submit(p_id BIGINT, p_remarks TEXT, p_completion_date DATE) RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t public.tasks := public.task_get_for_update(p_id); v_log BIGINT;
BEGIN
  IF t.assigned_to <> public.app_uid() THEN RAISE EXCEPTION 'Only the assigned employee can submit this task'; END IF;
  IF t.status NOT IN ('Accepted','In Progress','Rework Required') THEN RAISE EXCEPTION 'A % task cannot be submitted for approval', t.status; END IF;
  IF NULLIF(trim(p_remarks),'') IS NULL THEN RAISE EXCEPTION 'Write completion remarks'; END IF;
  IF p_completion_date IS NULL OR p_completion_date > (now() AT TIME ZONE 'Asia/Kolkata')::DATE THEN RAISE EXCEPTION 'Enter the actual completion date (today or earlier)'; END IF;
  UPDATE public.tasks SET status = 'Pending Approval', progress = 100, submitted_at = now(), actual_completion_date = p_completion_date,
    completion_remarks = trim(p_remarks), updated_at = now() WHERE id = p_id;
  v_log := public.task_log(p_id, 'Submitted for approval', t.status, 'Pending Approval', t.progress, 100::SMALLINT, p_remarks);
  PERFORM public.task_notify(t.reviewer_id, p_id, 'approval', 'Task submitted for approval: ' || t.title, NULL, 'submitted:' || v_log);
END $$;

CREATE FUNCTION public.task_review(p_id BIGINT, p_decision TEXT, p_remarks TEXT) RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t public.tasks := public.task_get_for_update(p_id); me INT := public.app_uid(); v_new TEXT; v_log BIGINT;
BEGIN
  IF t.status <> 'Pending Approval' THEN RAISE EXCEPTION 'This task is not waiting for approval'; END IF;
  IF t.assigned_to = me THEN
    IF NOT (public.is_vh() AND COALESCE((SELECT value = 'true'::JSONB FROM public.app_settings WHERE key = 'vertical_head_self_approval'), FALSE)) THEN
      RAISE EXCEPTION 'You cannot approve your own task';
    END IF;
  ELSIF NOT (t.reviewer_id = me OR public.has_authority(t)) THEN
    RAISE EXCEPTION 'You are not authorised to review this task';
  END IF;
  IF p_decision NOT IN ('approve','rework','info') THEN RAISE EXCEPTION 'Invalid decision'; END IF;
  IF p_decision <> 'approve' AND NULLIF(trim(p_remarks),'') IS NULL THEN RAISE EXCEPTION 'Write what needs to change'; END IF;
  v_new := CASE WHEN p_decision = 'approve' THEN 'Completed' ELSE 'Rework Required' END;
  UPDATE public.tasks SET status = v_new,
    approved_at = CASE WHEN p_decision = 'approve' THEN now() END,
    approved_by = CASE WHEN p_decision = 'approve' THEN me END,
    approval_remarks = NULLIF(trim(p_remarks),''), updated_at = now() WHERE id = p_id;
  v_log := public.task_log(p_id, CASE p_decision WHEN 'approve' THEN 'Approved' WHEN 'rework' THEN 'Returned for rework' ELSE 'More information requested' END,
    t.status, v_new, t.progress, t.progress, p_remarks);
  PERFORM public.task_notify(t.assigned_to, p_id, p_decision, CASE WHEN p_decision = 'approve' THEN 'Task approved: ' ELSE 'Task returned for correction: ' END || t.title, p_remarks, 'review:' || v_log);
  IF p_decision = 'approve' THEN
    PERFORM public.task_notify(t.created_by, p_id, 'approve', 'Task completed and approved: ' || t.title, NULL, 'review:' || v_log);
  END IF;
END $$;

CREATE FUNCTION public.task_reopen(p_id BIGINT, p_reason TEXT) RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t public.tasks := public.task_get_for_update(p_id); v_log BIGINT;
BEGIN
  IF t.status NOT IN ('Completed','Cancelled') THEN RAISE EXCEPTION 'Only completed or cancelled tasks can be reopened'; END IF;
  IF NOT (public.has_authority(t) OR (t.reviewer_id = public.app_uid() AND t.assigned_to <> public.app_uid())) THEN RAISE EXCEPTION 'Only the employee''s managers can reopen this task'; END IF;
  IF NULLIF(trim(p_reason),'') IS NULL THEN RAISE EXCEPTION 'A justification is required'; END IF;
  UPDATE public.tasks SET status = 'In Progress', approved_at = NULL, approved_by = NULL, updated_at = now() WHERE id = p_id;
  v_log := public.task_log(p_id, 'Reopened', t.status, 'In Progress', t.progress, t.progress, p_reason);
  PERFORM public.task_notify(t.assigned_to, p_id, 'reopened', 'Task reopened: ' || t.title, p_reason, 'reopened:' || v_log);
END $$;

CREATE FUNCTION public.task_cancel(p_id BIGINT, p_reason TEXT) RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t public.tasks := public.task_get_for_update(p_id); me INT := public.app_uid(); v_log BIGINT;
BEGIN
  IF t.status IN ('Completed','Cancelled','Archived') THEN RAISE EXCEPTION 'This task is already closed'; END IF;
  IF NOT (public.has_authority(t) OR (t.is_self_created AND t.assigned_to = me) OR (t.created_by = me AND t.assigned_to <> me)) THEN
    RAISE EXCEPTION 'You are not authorised to cancel this task';
  END IF;
  IF NULLIF(trim(p_reason),'') IS NULL THEN RAISE EXCEPTION 'A justification is required'; END IF;
  UPDATE public.tasks SET status = 'Cancelled', updated_at = now() WHERE id = p_id;
  v_log := public.task_log(p_id, 'Cancelled', t.status, 'Cancelled', t.progress, t.progress, p_reason);
  PERFORM public.task_notify(t.assigned_to, p_id, 'cancelled', 'Task cancelled: ' || t.title, p_reason, 'cancelled:' || v_log);
  PERFORM public.task_notify(t.created_by, p_id, 'cancelled', 'Task cancelled: ' || t.title, p_reason, 'cancelled:' || v_log);
END $$;

CREATE FUNCTION public.task_comment(p_id BIGINT, p_body TEXT, p_kind TEXT DEFAULT 'Comment') RETURNS BIGINT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t public.tasks; v_id BIGINT; v_name TEXT;
BEGIN
  IF public.app_uid() IS NULL THEN RAISE EXCEPTION 'You are not on the team list'; END IF;
  SELECT * INTO t FROM public.tasks WHERE id = p_id;
  IF NOT FOUND OR NOT public.can_view_task(p_id) THEN RAISE EXCEPTION 'Task not found'; END IF;
  INSERT INTO public.task_comments (task_id, user_id, kind, body) VALUES (p_id, public.app_uid(), COALESCE(NULLIF(p_kind,''),'Comment'), trim(p_body)) RETURNING id INTO v_id;
  UPDATE public.tasks SET updated_at = now() WHERE id = p_id;
  SELECT full_name INTO v_name FROM public.app_users WHERE id = public.app_uid();
  PERFORM public.task_notify(t.assigned_to, p_id, 'comment', v_name || ' commented on: ' || t.title, left(trim(p_body), 140), 'comment:' || v_id);
  PERFORM public.task_notify(t.created_by, p_id, 'comment', v_name || ' commented on: ' || t.title, left(trim(p_body), 140), 'comment:' || v_id);
  PERFORM public.task_notify(t.reviewer_id, p_id, 'comment', v_name || ' commented on: ' || t.title, left(trim(p_body), 140), 'comment:' || v_id);
  RETURN v_id;
END $$;

CREATE FUNCTION public.notifications_mark_read(p_ids BIGINT[] DEFAULT NULL) RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE n INT;
BEGIN
  UPDATE public.notifications SET read_at = now()
  WHERE user_id = public.app_uid() AND read_at IS NULL AND (p_ids IS NULL OR id = ANY (p_ids));
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $$;

-- ---------- Row Level Security -----------------------------------------
ALTER TABLE public.app_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.audit_log ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.task_categories ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.tasks ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.task_updates ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.task_comments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.notifications ENABLE ROW LEVEL SECURITY;

CREATE POLICY members_read ON public.app_settings FOR SELECT TO authenticated USING (public.app_uid() IS NOT NULL);
CREATE POLICY admins_read ON public.audit_log FOR SELECT TO authenticated USING (public.is_portal_admin());
CREATE POLICY members_read ON public.task_categories FOR SELECT TO authenticated USING (public.app_uid() IS NOT NULL);
CREATE POLICY admins_insert ON public.task_categories FOR INSERT TO authenticated WITH CHECK (public.is_portal_admin());
CREATE POLICY admins_update ON public.task_categories FOR UPDATE TO authenticated USING (public.is_portal_admin()) WITH CHECK (public.is_portal_admin());
CREATE POLICY visible_read ON public.tasks FOR SELECT TO authenticated USING (public.can_view_task(id));
CREATE POLICY visible_read ON public.task_updates FOR SELECT TO authenticated USING (public.can_view_task(task_id));
CREATE POLICY visible_read ON public.task_comments FOR SELECT TO authenticated USING (public.can_view_task(task_id));
CREATE POLICY own_read ON public.notifications FOR SELECT TO authenticated USING (user_id = public.app_uid());

-- Employees: portal admins (Vertical Head or Admin) edit; the guard trigger blocks self-changes
DROP POLICY IF EXISTS admins_update ON public.app_users;
CREATE POLICY admins_update ON public.app_users FOR UPDATE TO authenticated USING (public.is_portal_admin()) WITH CHECK (public.is_portal_admin());

-- Read-only viewer login sees the task data too
GRANT SELECT ON public.task_categories, public.tasks, public.task_updates, public.task_comments TO report_viewer;
CREATE POLICY viewer_read ON public.task_categories FOR SELECT TO report_viewer USING (TRUE);
CREATE POLICY viewer_read ON public.tasks FOR SELECT TO report_viewer USING (TRUE);
CREATE POLICY viewer_read ON public.task_updates FOR SELECT TO report_viewer USING (TRUE);
CREATE POLICY viewer_read ON public.task_comments FOR SELECT TO report_viewer USING (TRUE);
GRANT SELECT (manager_id, designation, is_vertical_head) ON public.app_users TO report_viewer;

-- Functions: nothing for anonymous visitors; actions only for signed-in team members
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon;
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA public FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.task_notify(INT,BIGINT,TEXT,TEXT,TEXT,TEXT), public.task_log(BIGINT,TEXT,TEXT,TEXT,SMALLINT,SMALLINT,TEXT,JSONB),
  public.task_get_for_update(BIGINT), public.app_users_guard(), public.app_users_audit() FROM authenticated;
GRANT EXECUTE ON FUNCTION public.app_role(), public.app_uid(), public.my_profile(), public.portal_profile(), public.add_member(TEXT,TEXT,TEXT), public.save_ticket(JSONB),
  public.is_vh(), public.is_portal_admin(), public.subordinate_ids(INT), public.can_manage_user(INT), public.can_view_task(BIGINT), public.has_authority(public.tasks),
  public.employee_save(JSONB), public.assignable_users(), public.task_create(JSONB), public.task_accept(BIGINT),
  public.task_raise_concern(BIGINT,TEXT,TEXT), public.task_resolve_concern(BIGINT,TEXT,DATE,TEXT), public.task_progress(BIGINT,INT,TEXT,TEXT),
  public.task_submit(BIGINT,TEXT,DATE), public.task_review(BIGINT,TEXT,TEXT), public.task_reopen(BIGINT,TEXT), public.task_cancel(BIGINT,TEXT),
  public.task_comment(BIGINT,TEXT,TEXT), public.notifications_mark_read(BIGINT[]) TO authenticated;

-- =====================================================================
-- CONFIGURATION DATA (editable later in the portal)
-- =====================================================================
-- Employee hierarchy. Existing team members (matched by name) are kept and linked; others are added
-- without email. An administrator adds each person's work email before they can sign in.
DO $$
DECLARE
  r RECORD;
  v_id INT;
BEGIN
  FOR r IN SELECT * FROM (VALUES
      (1,'Ramkumar Kushwaha',NULL,'Vertical Head, Sleep Health Solutions',TRUE),
      (2,'Keval','Ramkumar Kushwaha','Functional Management',FALSE),
      (3,'Kenil Patel','Ramkumar Kushwaha','Production Management',FALSE),
      (4,'Mudrakshi Bhandari','Ramkumar Kushwaha','Documentation',FALSE),
      (5,'Divyakumari Patel','Ramkumar Kushwaha','Documentation',FALSE),
      (6,'Shrikant Pandey','Keval',NULL,FALSE),
      (7,'Ritesh Lomte','Keval',NULL,FALSE),
      (8,'Akshay Ghule','Shrikant Pandey',NULL,FALSE),
      (9,'Parthik Patel','Shrikant Pandey',NULL,FALSE),
      (10,'Aanchal','Akshay Ghule',NULL,FALSE),
      (11,'Sanjay Patel','Kenil Patel',NULL,FALSE),
      (12,'Rupesh Binjhade','Kenil Patel',NULL,FALSE)) AS x(ord, name, manager, designation, vh)
    ORDER BY ord
  LOOP
    SELECT id INTO v_id FROM public.app_users WHERE lower(full_name) = lower(r.name) LIMIT 1;
    IF v_id IS NULL THEN
      INSERT INTO public.app_users (full_name, role, designation, is_vertical_head, is_active)
      VALUES (r.name, CASE WHEN r.vh THEN 'Admin' ELSE 'Viewer' END, r.designation, r.vh, TRUE) RETURNING id INTO v_id;
    ELSE
      UPDATE public.app_users SET designation = COALESCE(designation, r.designation), is_vertical_head = r.vh WHERE id = v_id;
    END IF;
    IF r.manager IS NOT NULL THEN
      UPDATE public.app_users SET manager_id = (SELECT id FROM public.app_users WHERE lower(full_name) = lower(r.manager) LIMIT 1) WHERE id = v_id;
    END IF;
  END LOOP;
END $$;

-- Functional categories and subcategories
DO $$
DECLARE c RECORD; v_parent INT; s TEXT; v_owner INT;
BEGIN
  FOR c IN SELECT * FROM (VALUES
    (1,'Research and Development','Keval', ARRAY['Product development','Product testing','Product validation','Technical evaluation','Feasibility studies','New product development','Product improvements','Technical troubleshooting']),
    (2,'Apps and Digital Solutions','Keval', ARRAY['riDream Patients','riDream Doctors','riDream Technicians','riDream Expert','Cloud platform','Website development','Software development','SDK integration','Device connectivity','Software bug fixing','Cybersecurity activities','Software testing','Release management']),
    (3,'Sales Activities','Keval', ARRAY['Sales support','Product demonstrations','Product training','Technical queries','Sales-related requirements','Sales team coordination']),
    (4,'Marketing Materials','Keval', ARRAY['Brochures','Standees','Product catalogues','Presentations','Promotional videos','Product graphics','Marketing material revisions','Design coordination']),
    (5,'Content Management','Keval', ARRAY['Website content','Product descriptions','Technical content','Product specifications','FAQs','Training content','Educational content']),
    (6,'Cross-functional Coordination','Keval', ARRAY['Vendor coordination','Service team coordination','IT coordination','Marketing coordination','Regulatory coordination','Sales coordination','Production coordination','Other departmental coordination']),
    (7,'Production Management','Kenil Patel', ARRAY['Production activities','Manufacturing activities','Assembly','Production planning','Material coordination','Production quality coordination','Production targets','Production issues','Process improvements','Production-related documentation coordination']),
    (8,'Documentation Management','Ramkumar Kushwaha', ARRAY['CE documentation','R&O activities','Individual product documentation','Product-wise production documentation','Technical documentation','Regulatory documentation','Audit-related documentation','Document preparation','Document revision','Document review','Document approval tracking'])
  ) AS x(ord, name, owner, subs) ORDER BY ord
  LOOP
    SELECT id INTO v_owner FROM public.app_users WHERE lower(full_name) = lower(c.owner) LIMIT 1;
    INSERT INTO public.task_categories (name, owner_id, sort_order) VALUES (c.name, v_owner, c.ord) RETURNING id INTO v_parent;
    FOR s IN SELECT unnest(c.subs) LOOP
      INSERT INTO public.task_categories (name, parent_id, owner_id) VALUES (s, v_parent, v_owner);
    END LOOP;
  END LOOP;
END $$;
