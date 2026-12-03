-- Run once in Supabase SQL Editor on an existing SleepHealth project.
BEGIN;

ALTER TABLE public.issues
  ADD COLUMN IF NOT EXISTS technician_name TEXT,
  ADD COLUMN IF NOT EXISTS technician_email TEXT,
  ADD COLUMN IF NOT EXISTS date_extracted DATE;

CREATE OR REPLACE VIEW public.v_tickets WITH (security_invoker = true) AS
SELECT i.ticket_no, c.name AS category, p.name AS product, d.serial_no,
       cu.name AS customer, cu.phone, cu.city,
       COALESCE(l.problem, i.issue_other) AS issue, i.issue_code,
       i.status, i.route, i.priority, i.spare_part, i.calibration_done,
       i.root_cause, i.solution, i.created_at, i.updated_at, i.closed_at, i.is_deleted,
       i.technician_name, i.technician_email, i.date_extracted
FROM public.issues i
JOIN public.device_units d ON d.id = i.device_unit_id
JOIN public.products p ON p.id = d.product_id
JOIN public.categories c ON c.id = p.category_id
LEFT JOIN public.customers cu ON cu.id = d.customer_id
LEFT JOIN public.issue_library l ON l.code = i.issue_code;

CREATE OR REPLACE FUNCTION public.save_ticket(j JSONB) RETURNS TEXT LANGUAGE plpgsql SET search_path = '' AS $$
DECLARE
  v_prod INT; v_cust INT; v_dev INT; v_code TEXT; v_other TEXT; v_no TEXT;
  v_route TEXT; v_hb TEXT; v_is_app BOOLEAN; v_technician_name TEXT;
  v_technician_email TEXT; v_date_extracted DATE; n INT := 0;
BEGIN
  IF public.app_role() IS NULL OR public.app_role() NOT IN ('Admin','Engineer') THEN
    RAISE EXCEPTION 'You do not have permission to save tickets';
  END IF;
  v_prod := NULLIF(j->>'product_id','')::INT;
  IF v_prod IS NULL OR NOT EXISTS (SELECT 1 FROM public.products WHERE id = v_prod) THEN
    RAISE EXCEPTION 'Choose the product';
  END IF;
  SELECT product_type = 'App' INTO v_is_app FROM public.products WHERE id = v_prod;
  IF NULLIF(trim(j->>'serial'),'') IS NULL THEN RAISE EXCEPTION 'Enter the serial number'; END IF;
  IF NULLIF(trim(j->>'description'),'') IS NULL THEN RAISE EXCEPTION 'Write what the customer reported'; END IF;

  v_technician_name := CASE WHEN v_is_app THEN NULLIF(trim(j->>'technician_name'),'') END;
  v_technician_email := CASE WHEN v_is_app THEN NULLIF(trim(j->>'technician_email'),'') END;
  IF v_technician_email IS NOT NULL AND v_technician_email !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$' THEN
    RAISE EXCEPTION 'Enter a valid technician email address';
  END IF;
  v_date_extracted := CASE WHEN v_is_app THEN NULLIF(trim(j->>'date_extracted'),'')::DATE END;

  v_code := NULLIF(j->>'issue_code','');
  v_other := NULLIF(trim(j->>'issue_other'),'');
  IF v_code IS NOT NULL THEN
    SELECT handled_by INTO v_hb FROM public.issue_library WHERE code = v_code;
    IF NOT FOUND THEN v_code := NULL; END IF;
  END IF;
  IF v_code IS NULL AND v_other IS NULL THEN
    RAISE EXCEPTION 'Choose an issue, or describe it under Other';
  END IF;

  SELECT id, customer_id INTO v_dev, v_cust
  FROM public.device_units
  WHERE product_id = v_prod AND serial_no = trim(j->>'serial') FOR UPDATE;
  IF j ?| ARRAY['customer_name', 'phone', 'city', 'dealer'] THEN
    IF v_cust IS NULL THEN
      INSERT INTO public.customers (name, phone, city, dealer_or_doctor)
      VALUES (NULLIF(trim(j->>'customer_name'),''), NULLIF(trim(j->>'phone'),''), NULLIF(trim(j->>'city'),''), NULLIF(trim(j->>'dealer'),'')) RETURNING id INTO v_cust;
    ELSE
      UPDATE public.customers SET name = NULLIF(trim(j->>'customer_name'),''), phone = NULLIF(trim(j->>'phone'),''),
        city = NULLIF(trim(j->>'city'),''), dealer_or_doctor = NULLIF(trim(j->>'dealer'),'') WHERE id = v_cust;
    END IF;
  END IF;
  IF v_dev IS NULL THEN
    INSERT INTO public.device_units (product_id, serial_no, customer_id, version, install_date, warranty_till)
    VALUES (v_prod, trim(j->>'serial'), v_cust, NULLIF(trim(j->>'version'),''), NULLIF(j->>'install_date','')::DATE, NULLIF(j->>'warranty_till','')::DATE)
    RETURNING id INTO v_dev;
  ELSE
    UPDATE public.device_units SET customer_id = v_cust, version = NULLIF(trim(j->>'version'),''),
      install_date = NULLIF(j->>'install_date','')::DATE, warranty_till = NULLIF(j->>'warranty_till','')::DATE WHERE id = v_dev;
  END IF;

  v_no := NULLIF(j->>'ticket_no','');
  IF v_no IS NULL THEN
    LOOP
      v_no := 'SH-' || to_char(now() AT TIME ZONE 'Asia/Kolkata', 'YYMMDD') || '-' || upper(substr(md5(random()::TEXT), 1, 4));
      EXIT WHEN NOT EXISTS (SELECT 1 FROM public.issues WHERE ticket_no = v_no);
      n := n + 1;
      IF n > 20 THEN RAISE EXCEPTION 'Could not create a ticket number'; END IF;
    END LOOP;
    v_route := CASE WHEN v_hb IN ('Patient','Clinician','Patient / clinician') THEN 'advice' ELSE 'repair' END;
    INSERT INTO public.issues (ticket_no, device_unit_id, issue_code, issue_other, technician_name, technician_email, date_extracted, description, priority, route, status, spare_part)
    VALUES (v_no, v_dev, v_code, CASE WHEN v_code IS NULL THEN v_other END, v_technician_name, v_technician_email, v_date_extracted, trim(j->>'description'),
            COALESCE(NULLIF(j->>'priority',''), 'Normal'), v_route, 'Open', 'None');
  ELSE
    UPDATE public.issues SET device_unit_id = v_dev, issue_code = v_code, issue_other = CASE WHEN v_code IS NULL THEN v_other END,
      technician_name = v_technician_name, technician_email = v_technician_email, date_extracted = v_date_extracted,
      description = trim(j->>'description'), priority = COALESCE(NULLIF(j->>'priority',''), 'Normal'), last_note = 'Details edited'
    WHERE ticket_no = v_no;
    IF NOT FOUND THEN RAISE EXCEPTION 'Ticket % not found', v_no; END IF;
  END IF;
  RETURN v_no;
END $$;

COMMIT;
