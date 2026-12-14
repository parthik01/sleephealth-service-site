-- Gives every new customer complaint the next number automatically (CC-007, CC-008, ...).
-- Already applied to the live project on 14 Dec 2026. Run once on any other existing project.
create or replace function ccr_private.assign_complaint_id() returns trigger language plpgsql set search_path = '' as $$
begin
  if new.complaint_id is null or btrim(new.complaint_id) = '' then
    perform pg_advisory_xact_lock(hashtext('public.complaints.complaint_id'));
    select 'CC-' || lpad((coalesce(max(substring(complaint_id from '^CC-(\d+)$')::int), 0) + 1)::text, 3, '0')
      into new.complaint_id from public.complaints;
  end if;
  return new;
end $$;
drop trigger if exists ccr_assign_id on public.complaints;
create trigger ccr_assign_id before insert on public.complaints for each row execute function ccr_private.assign_complaint_id();
