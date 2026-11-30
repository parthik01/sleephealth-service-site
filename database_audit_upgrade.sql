-- Run once in Supabase SQL Editor on an existing SleepHealth project.
-- New checklist and photo actions are recorded from this point forward.
BEGIN;

CREATE OR REPLACE FUNCTION public.audit_check_result() RETURNS trigger LANGUAGE plpgsql SET search_path = '' AS $$
DECLARE v_ticket TEXT; v_user INT; v_note TEXT;
BEGIN
  IF TG_OP = 'INSERT' THEN
    v_ticket := NEW.ticket_no;
    v_user := COALESCE(public.app_uid(), NEW.checked_by);
    v_note := format('Post-repair check %s marked %s', NEW.check_code, upper(NEW.result));
  ELSIF TG_OP = 'UPDATE' THEN
    IF NEW.result IS NOT DISTINCT FROM OLD.result THEN RETURN NEW; END IF;
    v_ticket := NEW.ticket_no;
    v_user := COALESCE(public.app_uid(), NEW.checked_by);
    v_note := format('Post-repair check %s changed from %s to %s', OLD.check_code, upper(OLD.result), upper(NEW.result));
  ELSE
    v_ticket := OLD.ticket_no;
    v_user := COALESCE(public.app_uid(), OLD.checked_by);
    v_note := format('Post-repair check %s cleared (was %s)', OLD.check_code, upper(OLD.result));
  END IF;
  INSERT INTO public.issue_updates (ticket_no, user_id, note) VALUES (v_ticket, v_user, v_note);
  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.audit_issue_photo() RETURNS trigger LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  INSERT INTO public.issue_updates (ticket_no, user_id, note)
  VALUES (NEW.ticket_no, COALESCE(public.app_uid(), NEW.uploaded_by), 'Photo uploaded');
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS check_results_audit_trg ON public.check_results;
CREATE TRIGGER check_results_audit_trg AFTER INSERT OR UPDATE OR DELETE ON public.check_results
FOR EACH ROW EXECUTE FUNCTION public.audit_check_result();

DROP TRIGGER IF EXISTS issue_photos_audit_trg ON public.issue_photos;
CREATE TRIGGER issue_photos_audit_trg AFTER INSERT ON public.issue_photos
FOR EACH ROW EXECUTE FUNCTION public.audit_issue_photo();

COMMIT;
