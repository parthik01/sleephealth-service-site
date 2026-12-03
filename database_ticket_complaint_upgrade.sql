BEGIN;
ALTER TABLE public.issues
  ADD COLUMN IF NOT EXISTS register_no BIGINT GENERATED ALWAYS AS IDENTITY UNIQUE,
  ADD COLUMN IF NOT EXISTS model_no TEXT,
  ADD COLUMN IF NOT EXISTS batch_lot_no TEXT,
  ADD COLUMN IF NOT EXISTS contact_email TEXT,
  ADD COLUMN IF NOT EXISTS complaint_source TEXT,
  ADD COLUMN IF NOT EXISTS complaint_category TEXT,
  ADD COLUMN IF NOT EXISTS date_received DATE,
  ADD COLUMN IF NOT EXISTS date_occurred DATE,
  ADD COLUMN IF NOT EXISTS severity TEXT,
  ADD COLUMN IF NOT EXISTS failure_mode TEXT,
  ADD COLUMN IF NOT EXISTS investigation TEXT,
  ADD COLUMN IF NOT EXISTS preventive_action TEXT,
  ADD COLUMN IF NOT EXISTS history_notes TEXT,
  ADD COLUMN IF NOT EXISTS target_closure_date DATE,
  ADD COLUMN IF NOT EXISTS authorised_person TEXT;

CREATE OR REPLACE FUNCTION public.save_complaint_ticket(j JSONB, complaint JSONB)
RETURNS TEXT LANGUAGE plpgsql SECURITY INVOKER SET search_path = '' AS $$
DECLARE
  ticket TEXT;
  details public.issues;
BEGIN
  IF NULLIF(j->>'ticket_no','') IS NOT NULL THEN
    PERFORM 1 FROM public.issues WHERE ticket_no = j->>'ticket_no'
      AND updated_at = (j->>'expected_updated_at')::TIMESTAMPTZ FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'This ticket changed. Reopen it before saving.'; END IF;
  END IF;
  SELECT * INTO details FROM jsonb_populate_record(NULL::public.issues, complaint);
  ticket := public.save_ticket(j);
  UPDATE public.issues SET
    model_no = details.model_no,
    batch_lot_no = details.batch_lot_no,
    contact_email = details.contact_email,
    complaint_source = details.complaint_source,
    complaint_category = details.complaint_category,
    date_received = details.date_received,
    date_occurred = details.date_occurred,
    severity = details.severity,
    failure_mode = details.failure_mode,
    investigation = details.investigation,
    root_cause = details.root_cause,
    solution = details.solution,
    preventive_action = details.preventive_action,
    history_notes = details.history_notes,
    target_closure_date = details.target_closure_date,
    authorised_person = details.authorised_person
  WHERE ticket_no = ticket;
  RETURN ticket;
END $$;
REVOKE ALL ON FUNCTION public.save_complaint_ticket(JSONB,JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_complaint_ticket(JSONB,JSONB) TO authenticated;
NOTIFY pgrst, 'reload schema';
COMMIT;
