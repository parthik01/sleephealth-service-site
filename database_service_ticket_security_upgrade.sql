CREATE OR REPLACE FUNCTION public.fill_user_cols() RETURNS trigger
LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  IF auth.uid() IS NULL THEN RETURN NEW; END IF;
  IF TG_TABLE_NAME = 'issues' THEN
    NEW.created_by := public.app_uid();
    NEW.created_at := now();
    NEW.updated_at := now();
    NEW.closed_at := NULL;
    IF NEW.status <> 'Open' OR NEW.is_deleted THEN
      RAISE EXCEPTION 'New tickets must be open and active';
    END IF;
  ELSIF TG_TABLE_NAME = 'issue_updates' THEN
    NEW.user_id := public.app_uid();
    NEW.at := now();
    IF pg_trigger_depth() = 1 THEN
      NEW.old_status := NULL;
      NEW.new_status := NULL;
    END IF;
  ELSIF TG_TABLE_NAME = 'issue_photos' THEN
    NEW.uploaded_by := public.app_uid();
    NEW.uploaded_at := now();
  ELSIF TG_TABLE_NAME = 'check_results' THEN
    NEW.checked_by := public.app_uid();
    NEW.checked_at := now();
  END IF;
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.guard_service_ticket_update() RETURNS trigger
LANGUAGE plpgsql SET search_path = '' AS $$
DECLARE ticket_category integer;
BEGIN
  IF auth.uid() IS NULL THEN RETURN NEW; END IF;
  NEW.created_by := OLD.created_by;
  NEW.created_at := OLD.created_at;
  NEW.closed_at := OLD.closed_at;
  IF NEW.status IS NOT DISTINCT FROM OLD.status THEN RETURN NEW; END IF;

  IF (OLD.status, NEW.status) NOT IN (
    ('Open', 'In progress'), ('Open', 'Closed'),
    ('In progress', 'Resolved'), ('Resolved', 'In progress'),
    ('Resolved', 'Closed'), ('Closed', 'Open')
  ) THEN
    RAISE EXCEPTION 'Invalid ticket status transition';
  END IF;
  IF OLD.status = 'Open' AND NEW.status = 'Closed' AND NEW.route <> 'advice' THEN
    RAISE EXCEPTION 'Only an advice ticket can be closed directly';
  END IF;
  IF NEW.status IN ('Resolved','Closed') AND NULLIF(btrim(NEW.solution), '') IS NULL THEN
    RAISE EXCEPTION 'Record the solution before resolving or closing';
  END IF;
  IF OLD.status = 'Closed' AND NULLIF(btrim(NEW.last_note), '') IS NULL THEN
    RAISE EXCEPTION 'Record a reason before reopening';
  END IF;
  IF NEW.status = 'Resolved' THEN
    IF NEW.route <> 'repair' OR NULLIF(btrim(NEW.root_cause), '') IS NULL THEN
      RAISE EXCEPTION 'Record the repair root cause before resolving';
    END IF;
    IF NOT NEW.calibration_done AND EXISTS (
      SELECT 1 FROM public.spare_parts
      WHERE name = NEW.spare_part AND needs_calibration_after
    ) THEN
      RAISE EXCEPTION 'Complete pressure calibration before resolving';
    END IF;
    SELECT p.category_id INTO ticket_category
    FROM public.device_units d JOIN public.products p ON p.id = d.product_id
    WHERE d.id = NEW.device_unit_id;
    IF EXISTS (
      SELECT 1 FROM public.repair_checks c
      WHERE c.category_id = ticket_category AND NOT c.is_optional
        AND NOT EXISTS (
          SELECT 1 FROM public.check_results r
          WHERE r.ticket_no = NEW.ticket_no AND r.check_code = c.code AND r.result = 'pass'
        )
    ) THEN
      RAISE EXCEPTION 'Complete required repair checks before resolving';
    END IF;
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS issues_guard_update ON public.issues;
CREATE TRIGGER issues_guard_update BEFORE UPDATE ON public.issues
  FOR EACH ROW EXECUTE FUNCTION public.guard_service_ticket_update();

REVOKE EXECUTE ON FUNCTION public.guard_service_ticket_update() FROM PUBLIC, anon, authenticated;
