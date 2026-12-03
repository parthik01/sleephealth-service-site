-- =====================================================================
-- SleepHealth Service Desk · complete database setup (Supabase, free plan)
-- Run ONCE in Supabase > SQL Editor on a NEW, empty project.
--
-- BEFORE RUNNING: go to the very end of this file and put YOUR name and
-- YOUR work email in the "FIRST ADMIN" line. Only listed emails can sign up.
-- =====================================================================

-- ---------- Tables ----------------------------------------------------
CREATE TABLE public.categories (id SMALLINT PRIMARY KEY, name TEXT NOT NULL UNIQUE);

CREATE TABLE public.products (
  id SERIAL PRIMARY KEY,
  category_id SMALLINT NOT NULL REFERENCES public.categories(id),
  name TEXT NOT NULL,
  product_type TEXT NOT NULL CHECK (product_type IN ('Device','App')),
  is_active BOOLEAN NOT NULL DEFAULT TRUE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (category_id, name));

CREATE TABLE public.app_users (
  id SERIAL PRIMARY KEY,
  full_name TEXT NOT NULL,
  email TEXT UNIQUE,
  role TEXT NOT NULL CHECK (role IN ('Admin','Engineer','Viewer')),
  external_id TEXT UNIQUE,
  auth_user_id UUID UNIQUE REFERENCES auth.users(id),
  is_active BOOLEAN NOT NULL DEFAULT TRUE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now());

CREATE TABLE public.issue_library (
  code TEXT PRIMARY KEY,
  category_id SMALLINT NOT NULL REFERENCES public.categories(id),
  problem TEXT NOT NULL, cause TEXT, solution TEXT,
  handled_by TEXT NOT NULL CHECK (handled_by IN ('Patient','Patient / clinician','Clinician','Service center','Service engineer')),
  spare_part TEXT, manual_ref TEXT,
  source TEXT NOT NULL DEFAULT 'Troubleshooting table' CHECK (source IN ('Troubleshooting table','Inspection test only','Field experience')),
  is_active BOOLEAN NOT NULL DEFAULT TRUE,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now());

CREATE TABLE public.repair_checks (
  code TEXT PRIMARY KEY,
  category_id SMALLINT NOT NULL REFERENCES public.categories(id),
  name TEXT NOT NULL, criteria TEXT NOT NULL,
  is_optional BOOLEAN NOT NULL DEFAULT FALSE,
  manual_ref TEXT, sort_order SMALLINT NOT NULL);

CREATE TABLE public.spare_parts (name TEXT PRIMARY KEY, needs_calibration_after BOOLEAN NOT NULL DEFAULT FALSE, manual_ref TEXT);

CREATE TABLE public.customers (
  id SERIAL PRIMARY KEY, name TEXT, phone TEXT, city TEXT, dealer_or_doctor TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now());
CREATE INDEX customers_phone_idx ON public.customers (phone);

CREATE TABLE public.device_units (
  id SERIAL PRIMARY KEY,
  product_id INT NOT NULL REFERENCES public.products(id),
  serial_no TEXT NOT NULL,
  customer_id INT REFERENCES public.customers(id),
  version TEXT, install_date DATE, warranty_till DATE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (product_id, serial_no));
CREATE INDEX device_units_customer_idx ON public.device_units (customer_id);

CREATE TABLE public.issues (
  ticket_no TEXT PRIMARY KEY,
  device_unit_id INT NOT NULL REFERENCES public.device_units(id),
  issue_code TEXT REFERENCES public.issue_library(code),
  issue_other TEXT,
  technician_name TEXT,
  technician_email TEXT,
  date_extracted DATE,
  description TEXT NOT NULL,
  priority TEXT NOT NULL DEFAULT 'Normal' CHECK (priority IN ('Low','Normal','High','Urgent')),
  route TEXT NOT NULL DEFAULT 'repair' CHECK (route IN ('repair','advice')),
  status TEXT NOT NULL DEFAULT 'Open' CHECK (status IN ('Open','In progress','Resolved','Closed')),
  root_cause TEXT, solution TEXT,
  spare_part TEXT REFERENCES public.spare_parts(name),
  calibration_done BOOLEAN NOT NULL DEFAULT FALSE,
  ai_suggestion JSONB,
  is_deleted BOOLEAN NOT NULL DEFAULT FALSE,
  created_by INT REFERENCES public.app_users(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  closed_at TIMESTAMPTZ,
  last_note TEXT,
  CHECK (issue_code IS NOT NULL OR issue_other IS NOT NULL),
  CHECK (status NOT IN ('Resolved','Closed') OR solution IS NOT NULL));
CREATE INDEX issues_status_idx ON public.issues (status) WHERE NOT is_deleted;
CREATE INDEX issues_device_idx ON public.issues (device_unit_id);
CREATE INDEX issues_code_idx ON public.issues (issue_code);
CREATE INDEX issues_spare_idx ON public.issues (spare_part);
CREATE INDEX issues_created_by_idx ON public.issues (created_by);

CREATE TABLE public.issue_photos (
  id SERIAL PRIMARY KEY,
  ticket_no TEXT NOT NULL REFERENCES public.issues(ticket_no),
  file_url TEXT NOT NULL, caption TEXT,
  uploaded_by INT REFERENCES public.app_users(id),
  uploaded_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  is_deleted BOOLEAN NOT NULL DEFAULT FALSE);
CREATE INDEX issue_photos_ticket_idx ON public.issue_photos (ticket_no);
CREATE INDEX issue_photos_user_idx ON public.issue_photos (uploaded_by);

CREATE TABLE public.issue_updates (
  id BIGSERIAL PRIMARY KEY,
  ticket_no TEXT NOT NULL REFERENCES public.issues(ticket_no),
  user_id INT REFERENCES public.app_users(id),
  at TIMESTAMPTZ NOT NULL DEFAULT now(),
  old_status TEXT, new_status TEXT, note TEXT);
CREATE INDEX issue_updates_ticket_idx ON public.issue_updates (ticket_no, at);
CREATE INDEX issue_updates_user_idx ON public.issue_updates (user_id);

CREATE TABLE public.check_results (
  ticket_no TEXT NOT NULL REFERENCES public.issues(ticket_no),
  check_code TEXT NOT NULL REFERENCES public.repair_checks(code),
  result TEXT NOT NULL CHECK (result IN ('pass','fail')),
  checked_by INT REFERENCES public.app_users(id),
  checked_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (ticket_no, check_code));
CREATE INDEX check_results_user_idx ON public.check_results (checked_by);
CREATE INDEX check_results_code_idx ON public.check_results (check_code);

-- ---------- Views -------------------------------------------------------
CREATE VIEW public.v_tickets WITH (security_invoker = true) AS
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

CREATE VIEW public.v_top_issues WITH (security_invoker = true) AS
SELECT i.issue_code, l.problem, count(*) AS tickets
FROM public.issues i JOIN public.issue_library l ON l.code = i.issue_code
WHERE NOT i.is_deleted GROUP BY i.issue_code, l.problem ORDER BY tickets DESC;

CREATE VIEW public.v_repeat_devices WITH (security_invoker = true) AS
SELECT p.name AS product, d.serial_no, count(*) AS tickets
FROM public.issues i JOIN public.device_units d ON d.id = i.device_unit_id JOIN public.products p ON p.id = d.product_id
WHERE NOT i.is_deleted GROUP BY p.name, d.serial_no HAVING count(*) > 1;

-- ---------- Who is the current user -------------------------------------
CREATE FUNCTION public.app_role() RETURNS TEXT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT role FROM public.app_users WHERE auth_user_id = auth.uid() AND is_active LIMIT 1 $$;
CREATE FUNCTION public.app_uid() RETURNS INT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT id FROM public.app_users WHERE auth_user_id = auth.uid() AND is_active LIMIT 1 $$;
CREATE FUNCTION public.my_profile() RETURNS TABLE (id INT, full_name TEXT, role TEXT, email TEXT)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT id, full_name, role, email FROM public.app_users WHERE auth_user_id = auth.uid() AND is_active LIMIT 1 $$;

-- ---------- Sign-up control: only listed emails, linked automatically ---
CREATE FUNCTION public.only_listed_signups() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.app_users WHERE lower(email) = lower(NEW.email) AND is_active) THEN
    RAISE EXCEPTION 'This email is not on the SleepHealth service team list. Ask your admin to add it first.';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER only_listed_signups BEFORE INSERT ON auth.users FOR EACH ROW EXECUTE FUNCTION public.only_listed_signups();

CREATE FUNCTION public.link_auth_user() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  UPDATE public.app_users SET auth_user_id = NEW.id WHERE lower(email) = lower(NEW.email) AND auth_user_id IS NULL;
  RETURN NEW;
END $$;
CREATE TRIGGER on_auth_user_created AFTER INSERT ON auth.users FOR EACH ROW EXECUTE FUNCTION public.link_auth_user();

CREATE FUNCTION public.add_member(p_email TEXT, p_name TEXT, p_role TEXT) RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v INT; e TEXT := lower(trim(p_email));
BEGIN
  IF public.app_role() IS DISTINCT FROM 'Admin' THEN RAISE EXCEPTION 'Only admins can add team members'; END IF;
  IF e !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'Enter a valid email'; END IF;
  IF p_role NOT IN ('Admin','Engineer','Viewer') THEN RAISE EXCEPTION 'Role must be Admin, Engineer or Viewer'; END IF;
  INSERT INTO public.app_users (full_name, email, role) VALUES (COALESCE(NULLIF(trim(p_name),''), e), e, p_role)
  ON CONFLICT (email) DO UPDATE SET full_name = EXCLUDED.full_name, role = EXCLUDED.role, is_active = TRUE
  RETURNING id INTO v;
  UPDATE public.app_users SET auth_user_id = (SELECT id FROM auth.users WHERE lower(email) = e LIMIT 1)
  WHERE id = v AND auth_user_id IS NULL;
  RETURN v;
END $$;

-- ---------- Protection: nothing is ever deleted --------------------------
CREATE FUNCTION public.block_delete() RETURNS trigger LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN RAISE EXCEPTION 'Rows in % cannot be deleted. Set is_deleted = true instead.', TG_TABLE_NAME; END $$;
CREATE TRIGGER issues_no_delete BEFORE DELETE ON public.issues FOR EACH ROW EXECUTE FUNCTION public.block_delete();
CREATE TRIGGER issue_updates_no_delete BEFORE DELETE ON public.issue_updates FOR EACH ROW EXECUTE FUNCTION public.block_delete();
CREATE TRIGGER issue_photos_no_delete BEFORE DELETE ON public.issue_photos FOR EACH ROW EXECUTE FUNCTION public.block_delete();

CREATE FUNCTION public.block_update() RETURNS trigger LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN RAISE EXCEPTION 'History in % is append-only.', TG_TABLE_NAME; END $$;
CREATE TRIGGER issue_updates_append_only BEFORE UPDATE ON public.issue_updates FOR EACH ROW EXECUTE FUNCTION public.block_update();

-- ---------- Automatic history and "who did it" ---------------------------
CREATE FUNCTION public.fill_user_cols() RETURNS trigger LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  IF TG_TABLE_NAME = 'issues' THEN NEW.created_by := COALESCE(NEW.created_by, public.app_uid());
  ELSIF TG_TABLE_NAME = 'issue_updates' THEN NEW.user_id := COALESCE(NEW.user_id, public.app_uid());
  ELSIF TG_TABLE_NAME = 'issue_photos' THEN NEW.uploaded_by := COALESCE(NEW.uploaded_by, public.app_uid());
  ELSIF TG_TABLE_NAME = 'check_results' THEN NEW.checked_by := COALESCE(public.app_uid(), NEW.checked_by); NEW.checked_at := now();
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER issues_fill BEFORE INSERT ON public.issues FOR EACH ROW EXECUTE FUNCTION public.fill_user_cols();
CREATE TRIGGER issue_updates_fill BEFORE INSERT ON public.issue_updates FOR EACH ROW EXECUTE FUNCTION public.fill_user_cols();
CREATE TRIGGER issue_photos_fill BEFORE INSERT ON public.issue_photos FOR EACH ROW EXECUTE FUNCTION public.fill_user_cols();
CREATE TRIGGER check_results_fill BEFORE INSERT OR UPDATE ON public.check_results FOR EACH ROW EXECUTE FUNCTION public.fill_user_cols();

CREATE FUNCTION public.audit_check_result() RETURNS trigger LANGUAGE plpgsql SET search_path = '' AS $$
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
CREATE TRIGGER check_results_audit_trg AFTER INSERT OR UPDATE OR DELETE ON public.check_results
FOR EACH ROW EXECUTE FUNCTION public.audit_check_result();

CREATE FUNCTION public.audit_issue_photo() RETURNS trigger LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  INSERT INTO public.issue_updates (ticket_no, user_id, note)
  VALUES (NEW.ticket_no, COALESCE(public.app_uid(), NEW.uploaded_by), 'Photo uploaded');
  RETURN NEW;
END $$;
CREATE TRIGGER issue_photos_audit_trg AFTER INSERT ON public.issue_photos
FOR EACH ROW EXECUTE FUNCTION public.audit_issue_photo();

CREATE FUNCTION public.issues_created() RETURNS trigger LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  INSERT INTO public.issue_updates (ticket_no, user_id, new_status, note) VALUES (NEW.ticket_no, NEW.created_by, NEW.status, 'Ticket created');
  RETURN NEW;
END $$;
CREATE TRIGGER issues_created_trg AFTER INSERT ON public.issues FOR EACH ROW EXECUTE FUNCTION public.issues_created();

CREATE FUNCTION public.issues_touch() RETURNS trigger LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  IF NEW.is_deleted IS DISTINCT FROM OLD.is_deleted AND auth.uid() IS NOT NULL AND public.app_role() IS DISTINCT FROM 'Admin' THEN
    RAISE EXCEPTION 'Only admins can remove or restore tickets';
  END IF;
  NEW.updated_at := now();
  IF NEW.status IS DISTINCT FROM OLD.status THEN
    INSERT INTO public.issue_updates (ticket_no, user_id, old_status, new_status, note)
    VALUES (NEW.ticket_no, public.app_uid(), OLD.status, NEW.status, COALESCE(NULLIF(NEW.last_note,''), 'Status changed'));
    IF NEW.status = 'Closed' THEN NEW.closed_at := now(); ELSIF OLD.status = 'Closed' THEN NEW.closed_at := NULL; END IF;
  ELSIF NULLIF(NEW.last_note,'') IS NOT NULL THEN
    INSERT INTO public.issue_updates (ticket_no, user_id, note) VALUES (NEW.ticket_no, public.app_uid(), NEW.last_note);
  END IF;
  NEW.last_note := NULL;
  RETURN NEW;
END $$;
CREATE TRIGGER issues_touch_trg BEFORE UPDATE ON public.issues FOR EACH ROW EXECUTE FUNCTION public.issues_touch();

-- ---------- Create / edit a ticket in one call ---------------------------
CREATE FUNCTION public.save_ticket(j JSONB) RETURNS TEXT LANGUAGE plpgsql SET search_path = '' AS $$
DECLARE v_prod INT; v_cust INT; v_dev INT; v_code TEXT; v_other TEXT; v_no TEXT; v_route TEXT; v_hb TEXT; v_is_app BOOLEAN; v_technician_name TEXT; v_technician_email TEXT; v_date_extracted DATE; n INT := 0;
BEGIN
  IF public.app_role() IS NULL OR public.app_role() NOT IN ('Admin','Engineer') THEN RAISE EXCEPTION 'You do not have permission to save tickets'; END IF;
  v_prod := NULLIF(j->>'product_id','')::INT;
  IF v_prod IS NULL OR NOT EXISTS (SELECT 1 FROM public.products WHERE id = v_prod) THEN RAISE EXCEPTION 'Choose the product'; END IF;
  SELECT product_type = 'App' INTO v_is_app FROM public.products WHERE id = v_prod;
  IF NULLIF(trim(j->>'serial'),'') IS NULL THEN RAISE EXCEPTION 'Enter the serial number'; END IF;
  IF NULLIF(trim(j->>'description'),'') IS NULL THEN RAISE EXCEPTION 'Write what the customer reported'; END IF;
  v_technician_name := CASE WHEN v_is_app THEN NULLIF(trim(j->>'technician_name'),'') END;
  v_technician_email := CASE WHEN v_is_app THEN NULLIF(trim(j->>'technician_email'),'') END;
  IF v_technician_email IS NOT NULL AND v_technician_email !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$' THEN RAISE EXCEPTION 'Enter a valid technician email address'; END IF;
  v_date_extracted := CASE WHEN v_is_app THEN NULLIF(trim(j->>'date_extracted'),'')::DATE END;
  v_code := NULLIF(j->>'issue_code',''); v_other := NULLIF(trim(j->>'issue_other'),'');
  IF v_code IS NOT NULL THEN SELECT handled_by INTO v_hb FROM public.issue_library WHERE code = v_code;
    IF NOT FOUND THEN v_code := NULL; END IF; END IF;
  IF v_code IS NULL AND v_other IS NULL THEN RAISE EXCEPTION 'Choose an issue, or describe it under Other'; END IF;

  SELECT id, customer_id INTO v_dev, v_cust FROM public.device_units WHERE product_id = v_prod AND serial_no = trim(j->>'serial') FOR UPDATE;
  IF j ?| ARRAY['customer_name', 'phone', 'city', 'dealer'] THEN
    IF v_cust IS NULL THEN
      INSERT INTO public.customers (name, phone, city, dealer_or_doctor)
      VALUES (NULLIF(trim(j->>'customer_name'),''), NULLIF(trim(j->>'phone'),''), NULLIF(trim(j->>'city'),''), NULLIF(trim(j->>'dealer'),''))
      RETURNING id INTO v_cust;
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
      n := n + 1; IF n > 20 THEN RAISE EXCEPTION 'Could not create a ticket number'; END IF;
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

-- ---------- Row Level Security: every table locked by default -----------
ALTER TABLE public.categories ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.products ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.app_users ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.issue_library ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.repair_checks ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.spare_parts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.customers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.device_units ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.issues ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.issue_photos ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.issue_updates ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.check_results ENABLE ROW LEVEL SECURITY;

CREATE POLICY members_read ON public.categories FOR SELECT TO authenticated USING (public.app_role() IS NOT NULL);
CREATE POLICY members_read ON public.products FOR SELECT TO authenticated USING (public.app_role() IS NOT NULL);
CREATE POLICY admins_insert ON public.products FOR INSERT TO authenticated WITH CHECK (public.app_role() = 'Admin');
CREATE POLICY admins_update ON public.products FOR UPDATE TO authenticated USING (public.app_role() = 'Admin') WITH CHECK (public.app_role() = 'Admin');
CREATE POLICY members_read ON public.issue_library FOR SELECT TO authenticated USING (public.app_role() IS NOT NULL);
CREATE POLICY admins_insert ON public.issue_library FOR INSERT TO authenticated WITH CHECK (public.app_role() = 'Admin');
CREATE POLICY admins_update ON public.issue_library FOR UPDATE TO authenticated USING (public.app_role() = 'Admin') WITH CHECK (public.app_role() = 'Admin');
CREATE POLICY members_read ON public.repair_checks FOR SELECT TO authenticated USING (public.app_role() IS NOT NULL);
CREATE POLICY members_read ON public.spare_parts FOR SELECT TO authenticated USING (public.app_role() IS NOT NULL);
CREATE POLICY members_read ON public.app_users FOR SELECT TO authenticated USING (public.app_role() IS NOT NULL);
CREATE POLICY admins_update ON public.app_users FOR UPDATE TO authenticated USING (public.app_role() = 'Admin') WITH CHECK (public.app_role() = 'Admin');
CREATE POLICY members_read ON public.customers FOR SELECT TO authenticated USING (public.app_role() IS NOT NULL);
CREATE POLICY staff_insert ON public.customers FOR INSERT TO authenticated WITH CHECK (public.app_role() IN ('Admin','Engineer'));
CREATE POLICY staff_update ON public.customers FOR UPDATE TO authenticated USING (public.app_role() IN ('Admin','Engineer')) WITH CHECK (public.app_role() IN ('Admin','Engineer'));
CREATE POLICY members_read ON public.device_units FOR SELECT TO authenticated USING (public.app_role() IS NOT NULL);
CREATE POLICY staff_insert ON public.device_units FOR INSERT TO authenticated WITH CHECK (public.app_role() IN ('Admin','Engineer'));
CREATE POLICY staff_update ON public.device_units FOR UPDATE TO authenticated USING (public.app_role() IN ('Admin','Engineer')) WITH CHECK (public.app_role() IN ('Admin','Engineer'));
CREATE POLICY members_read ON public.issues FOR SELECT TO authenticated USING (public.app_role() IS NOT NULL);
CREATE POLICY staff_insert ON public.issues FOR INSERT TO authenticated WITH CHECK (public.app_role() IN ('Admin','Engineer'));
CREATE POLICY staff_update ON public.issues FOR UPDATE TO authenticated USING (public.app_role() IN ('Admin','Engineer')) WITH CHECK (public.app_role() IN ('Admin','Engineer'));
CREATE POLICY members_read ON public.issue_photos FOR SELECT TO authenticated USING (public.app_role() IS NOT NULL);
CREATE POLICY staff_insert ON public.issue_photos FOR INSERT TO authenticated WITH CHECK (public.app_role() IN ('Admin','Engineer'));
CREATE POLICY members_read ON public.issue_updates FOR SELECT TO authenticated USING (public.app_role() IS NOT NULL);
CREATE POLICY staff_insert ON public.issue_updates FOR INSERT TO authenticated WITH CHECK (public.app_role() IN ('Admin','Engineer'));
CREATE POLICY members_read ON public.check_results FOR SELECT TO authenticated USING (public.app_role() IS NOT NULL);
CREATE POLICY staff_insert ON public.check_results FOR INSERT TO authenticated WITH CHECK (public.app_role() IN ('Admin','Engineer'));
CREATE POLICY staff_update ON public.check_results FOR UPDATE TO authenticated USING (public.app_role() IN ('Admin','Engineer')) WITH CHECK (public.app_role() IN ('Admin','Engineer'));
CREATE POLICY staff_delete ON public.check_results FOR DELETE TO authenticated USING (public.app_role() IN ('Admin','Engineer'));

-- ---------- Private photo storage ---------------------------------------
INSERT INTO storage.buckets (id, name, public) VALUES ('issue-photos', 'issue-photos', false) ON CONFLICT (id) DO NOTHING;
CREATE POLICY "members read issue photos" ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'issue-photos' AND public.app_role() IS NOT NULL);
CREATE POLICY "staff upload issue photos" ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'issue-photos' AND public.app_role() IN ('Admin','Engineer'));

-- ---------- Lock down function and anonymous access ---------------------
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA public FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.app_role(), public.app_uid(), public.my_profile(),
  public.add_member(TEXT,TEXT,TEXT), public.save_ticket(JSONB), public.save_complaint_ticket(JSONB,JSONB) TO authenticated;
REVOKE EXECUTE ON FUNCTION public.link_auth_user(), public.only_listed_signups() FROM authenticated;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM anon;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON TABLES FROM anon;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON SEQUENCES FROM anon;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE EXECUTE ON FUNCTIONS FROM anon;

-- ---------- Read-only login for viewing (set its password separately) ---
CREATE ROLE report_viewer LOGIN NOINHERIT CONNECTION LIMIT 3;
ALTER ROLE report_viewer SET default_transaction_read_only = on;
ALTER ROLE report_viewer SET statement_timeout = '30s';
GRANT USAGE ON SCHEMA public TO report_viewer;
GRANT SELECT ON public.categories, public.products, public.issue_library, public.repair_checks, public.spare_parts,
  public.customers, public.device_units, public.issues, public.issue_photos, public.issue_updates, public.check_results,
  public.v_tickets, public.v_top_issues, public.v_repeat_devices TO report_viewer;
GRANT SELECT (id, full_name, role, is_active) ON public.app_users TO report_viewer;
CREATE POLICY viewer_read ON public.categories     FOR SELECT TO report_viewer USING (true);
CREATE POLICY viewer_read ON public.products       FOR SELECT TO report_viewer USING (true);
CREATE POLICY viewer_read ON public.issue_library  FOR SELECT TO report_viewer USING (true);
CREATE POLICY viewer_read ON public.repair_checks  FOR SELECT TO report_viewer USING (true);
CREATE POLICY viewer_read ON public.spare_parts    FOR SELECT TO report_viewer USING (true);
CREATE POLICY viewer_read ON public.customers      FOR SELECT TO report_viewer USING (true);
CREATE POLICY viewer_read ON public.device_units   FOR SELECT TO report_viewer USING (true);
CREATE POLICY viewer_read ON public.issues         FOR SELECT TO report_viewer USING (true);
CREATE POLICY viewer_read ON public.issue_photos   FOR SELECT TO report_viewer USING (true);
CREATE POLICY viewer_read ON public.issue_updates  FOR SELECT TO report_viewer USING (true);
CREATE POLICY viewer_read ON public.check_results  FOR SELECT TO report_viewer USING (true);
CREATE POLICY viewer_read ON public.app_users      FOR SELECT TO report_viewer USING (true);

-- =====================================================================
-- STARTING DATA (from the PAP series service manual)
-- =====================================================================
INSERT INTO public.categories (id, name) VALUES (1,'Diagnostic'),(2,'Therapeutic'),(3,'COPD'),(4,'Apps / web');

INSERT INTO public.products (category_id, name, product_type) VALUES
 (2,'BreathFlex APAP','Device'),(2,'PAP series CPAP','Device'),(2,'PAP series BiPAP ST25','Device'),(2,'PAP series BiPAP ST30','Device'),
 (1,'Turium Pro PSG Analyser','Device'),(4,'riDream Patient app','App'),(4,'riDream Doctor app','App'),(4,'riDream Expert app','App'),(4,'SleepHealth website','App');

INSERT INTO public.spare_parts (name, needs_calibration_after, manual_ref) VALUES
 ('None',FALSE,NULL),('Main board',TRUE,'§1.4.1 E'),('Sensor board',TRUE,'§1.4.3'),('Switch key board',FALSE,'§1.4.2'),
 ('Screen',FALSE,'§1.4.1 F'),('Motor',TRUE,'§1.4.4'),('Heating elements',FALSE,'§1.4.5'),('Silicone air resistance',TRUE,'§4'),
 ('Mask',FALSE,NULL),('Air tubing',FALSE,NULL),('Other',FALSE,NULL);

INSERT INTO public.repair_checks (code, category_id, name, criteria, is_optional, manual_ref, sort_order) VALUES
 ('appearance',2,'Appearance','Even cover gap, cover not loose, no rattle when shaken',FALSE,'§3.1',1),
 ('screen',2,'Screen','Screen turns on with power connected',FALSE,'§3.2',2),
 ('range',2,'Pressure range','IPAP 4.0 to 20/25/30, EPAP 4.0 to 20 cmH2O',FALSE,'§3.3',3),
 ('tolerance',2,'Pressure tolerance','Within model tolerance at 4, 10 and 20 cmH2O',FALSE,'§3.4',4),
 ('ramp',2,'Ramp','10 cmH2O, 1 min ramp: reached in 48–72 s',TRUE,'§3.5',5),
 ('autoon',2,'Auto ON','Deep breath into mask starts the device',FALSE,'§3.6',6),
 ('autooff',2,'Auto OFF','Stops when mask or tubing off for 30 s',FALSE,'§3.6',7),
 ('maskoff',2,'Mask-off alarm','Sound + screen prompt within 20 s',FALSE,'§3.7.1',8),
 ('suffoc',2,'Suffocation alarm','Alarm + message within 30 s of blocking mask',FALSE,'§3.7.2',9),
 ('poweroff',2,'Power-off alarm','Alarm on power loss, clears on power key',FALSE,'§3.7.3',10),
 ('preheat',2,'Preheat','Humidity 5, tube 30°C, 5 min: plate and tube warm',FALSE,'§3.8',11),
 ('network',2,'Network','Signal icon shows with SIM inserted',FALSE,'§3.9',12),
 ('bluetooth',2,'Bluetooth','Oximeter SpO2 and pulse show on screen',FALSE,'§3.10',13),
 ('noise',2,'Noise','No obvious vibration or noise',TRUE,'§3.11',14),
 ('aging',2,'Aging test','Runs continuously 5 hours or more',FALSE,'§3.12',15),
 ('cal',2,'Pressure check after calibration','4 cmH2O: 34.4–45.6 mmH2O; 10 cmH2O: 92–108 mmH2O',FALSE,'§4.3',16);

INSERT INTO public.issue_library (code, category_id, problem, cause, solution, handled_by, spare_part, manual_ref, source) VALUES
 ('PAP-01',2,'Nose and throat dry and irritated','Air is too dry','Increase the humidifier temperature, or consult a doctor','Patient / clinician',NULL,'§2, p.12','Troubleshooting table'),
 ('PAP-02',2,'Nose feels cold','Room temperature is too low','Increase the room temperature','Patient',NULL,'§2, p.12','Troubleshooting table'),
 ('PAP-03',2,'Mouth and throat dry','Breathing through the mouth; machine pressure not enough','Consult a doctor','Clinician',NULL,'§2, p.12','Troubleshooting table'),
 ('PAP-04',2,'Eyes sting or feel dry','Mask leakage; improper mask size','Adjust mask position and headband tightness; ask the doctor whether the mask needs replacing; replace an aged or damaged mask; try other mask models','Patient / clinician','Mask','§2, p.12','Troubleshooting table'),
 ('PAP-05',2,'Skin where the mask touches is red or inflamed','Headband too tight; unsuitable mask model; allergy to mask material','Adjust the headband; try other mask models; consult a doctor','Patient / clinician','Mask','§2, p.12','Troubleshooting table'),
 ('PAP-06',2,'Water in the mask','Room temperature too low, so water condenses in the mask','Lower the humidifier temperature or raise the room temperature; wrap the air tubing in a towel or soft fabric','Patient',NULL,'§2, p.12','Troubleshooting table'),
 ('PAP-07',2,'Pressure higher than setting, or big pressure fluctuation','Machine failure','Contact the service center or local distributor','Service center',NULL,'§2, p.12','Troubleshooting table'),
 ('PAP-08',2,'Nose, sinus or ear pain','Inflammation','Stop use and consult a doctor','Clinician',NULL,'§2, p.12','Troubleshooting table'),
 ('PAP-09',2,'Sleep apnea symptoms return (e.g. daytime sleepiness)','Therapy pressure need changed due to weight, nasal congestion or drinking','Consult a doctor','Clinician',NULL,'§2, p.12','Troubleshooting table'),
 ('PAP-10',2,'Inhaled air feels too hot','Air inlet blocked; machine too close to a wall, curtain or object blocking airflow','Check the air inlet; move the machine at least 20 cm away from walls, curtains etc.','Patient',NULL,'§2, p.13','Troubleshooting table'),
 ('PAP-11',2,'No airflow output','Machine failure','Contact the service center or local distributor','Service center',NULL,'§2, p.13','Troubleshooting table'),
 ('PAP-12',2,'Output airflow too small','Device is in ramp; air inlet blocked','Shorten the ramp time; check the air inlet','Patient',NULL,'§2, p.13','Troubleshooting table'),
 ('PAP-13',2,'Motor often runs at very high speed','Machine air leakage','Contact the service center or local distributor','Service center',NULL,'§2, p.13','Troubleshooting table'),
 ('PAP-14',2,'Device does not work','Machine failure','Contact the service center or local distributor','Service center',NULL,'§2, p.13','Troubleshooting table'),
 ('PAP-15',2,'Device only produces low pressure','Therapy pressure has been reset; ramp time is set','Consult a doctor; cancel or reset the ramp time','Patient / clinician',NULL,'§2, p.13','Troubleshooting table'),
 ('PAP-16',2,'Loud noise (tubing or mask)','Air tubing not connected or connected incorrectly; leakage in mask or tubing','Check the air tubing connection; check the tubing for leaks','Patient',NULL,'§2, p.13','Troubleshooting table'),
 ('PAP-17',2,'Motor does not work','Motor failure','Replace the motor','Service engineer','Motor','§2 p.13; §1.4.4','Troubleshooting table'),
 ('PAP-18',2,'Motor works but pressure is too low','Pressure not calibrated','Calibrate the pressure','Service engineer',NULL,'§2 p.13; §4','Troubleshooting table'),
 ('PAP-19',2,'No display on the screen','Screen failure','Replace the screen','Service engineer','Screen','§2 p.13; §1.4.1 F','Troubleshooting table'),
 ('PAP-20',2,'Screen black and motor does not work','Main board failure','Replace the main board','Service engineer','Main board','§2 p.13; §1.4.1 E','Troubleshooting table'),
 ('PAP-21',2,'Humidifier does not heat','Heating element failure','Replace the heating elements','Service engineer','Heating elements','§2 p.13; §1.4.5','Troubleshooting table'),
 ('PAP-22',2,'Loud noise (from inside the device)','Motor not installed correctly','Reinstall the motor','Service engineer',NULL,'§2 p.13; §1.4.4','Troubleshooting table'),
 ('PAP-23',2,'Cover gap uneven, loose cover, or rattling inside when shaken','Not given in manual','Not given in manual: escalate to service center / OEM','Service engineer',NULL,'§3.1','Inspection test only'),
 ('PAP-24',2,'Pressure outside tolerance during check','Not given in manual','Recalibrate pressure (§4), then re-check (§4.3)','Service engineer',NULL,'§3.4; §4.3','Inspection test only'),
 ('PAP-25',2,'Ramp does not reach set pressure in 48–72 s (1 min ramp)','Not given in manual','Not given in manual: escalate to service center / OEM','Service engineer',NULL,'§3.5','Inspection test only'),
 ('PAP-26',2,'Auto ON/OFF does not work','Not given in manual','Not given in manual: escalate to service center / OEM','Service engineer',NULL,'§3.6','Inspection test only'),
 ('PAP-27',2,'Mask-off, suffocation or power-off alarm does not sound','Not given in manual','Not given in manual: escalate to service center / OEM','Service engineer',NULL,'§3.7','Inspection test only'),
 ('PAP-28',2,'Heated tubing does not warm in preheat test','Not given in manual','Not given in manual: escalate to service center / OEM','Service engineer',NULL,'§3.8','Inspection test only'),
 ('PAP-29',2,'No network signal icon with SIM inserted','Not given in manual','Not given in manual: escalate to service center / OEM','Service engineer',NULL,'§3.9','Inspection test only'),
 ('PAP-30',2,'Pulse oximeter SpO2 / pulse not shown (Bluetooth)','Not given in manual','Not given in manual: escalate to service center / OEM','Service engineer',NULL,'§3.10','Inspection test only'),
 ('PAP-31',2,'Device stops before 5 hours of continuous running','Not given in manual','Not given in manual: escalate to service center / OEM','Service engineer',NULL,'§3.12','Inspection test only');

-- =====================================================================
-- FIRST ADMIN  >>> EDIT THIS LINE BEFORE RUNNING <<<
-- =====================================================================
INSERT INTO public.app_users (full_name, email, role) VALUES ('Your Name', lower('your.email@company.com'), 'Admin');
