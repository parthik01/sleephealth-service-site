-- Group tasks + phone (web push) notifications. Already applied to the live project on 14 Dec 2026.
-- For another project: run this once, deploy supabase/functions/send-push (verify_jwt off),
-- then call the function once with body {"init":true} so it creates the push keys in the vault.

-- ---------- Group tasks ----------
ALTER TABLE public.tasks ADD COLUMN IF NOT EXISTS group_no TEXT;
CREATE INDEX IF NOT EXISTS tasks_group_idx ON public.tasks (group_no);
CREATE SEQUENCE IF NOT EXISTS public.task_group_seq;
CREATE OR REPLACE FUNCTION public.task_create_group(j JSONB, p_assignees INT[]) RETURNS TABLE (task_no TEXT)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_group TEXT; v_no TEXT; a INT; v_list INT[];
BEGIN
  IF public.app_uid() IS NULL THEN RAISE EXCEPTION 'You are not on the team list'; END IF;
  SELECT array_agg(DISTINCT x) INTO v_list FROM unnest(p_assignees) x WHERE x IS NOT NULL;
  IF v_list IS NULL OR cardinality(v_list) < 2 THEN RAISE EXCEPTION 'Choose at least two people for a group task'; END IF;
  IF cardinality(v_list) > 50 THEN RAISE EXCEPTION 'A group task can have at most 50 people'; END IF;
  IF COALESCE((j->>'completed')::BOOLEAN, FALSE) THEN RAISE EXCEPTION 'A group task cannot be recorded as already completed'; END IF;
  v_group := 'GRP-' || to_char(now() AT TIME ZONE 'Asia/Kolkata', 'YYMM') || '-' || lpad(nextval('public.task_group_seq')::TEXT, 4, '0');
  FOREACH a IN ARRAY v_list LOOP
    v_no := public.task_create(j - 'completed' || jsonb_build_object('assigned_to', a));
    UPDATE public.tasks t SET group_no = v_group WHERE t.task_no = v_no;
    PERFORM public.task_log((SELECT id FROM public.tasks t WHERE t.task_no = v_no), 'Part of group task', NULL, NULL, NULL, NULL,
      'Group ' || v_group || ' · ' || cardinality(v_list) || ' people');
    task_no := v_no; RETURN NEXT;
  END LOOP;
END $$;
CREATE OR REPLACE FUNCTION public.task_group_summary(p_group TEXT)
RETURNS TABLE (id BIGINT, task_no TEXT, assignee TEXT, status TEXT, progress SMALLINT, current_due DATE)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT t.id, t.task_no, u.full_name, t.status, t.progress, t.current_due
  FROM public.tasks t JOIN public.app_users u ON u.id = t.assigned_to
  WHERE t.group_no = p_group AND EXISTS (SELECT 1 FROM public.tasks v WHERE v.group_no = p_group AND public.can_view_task(v.id))
  ORDER BY u.full_name $$;
REVOKE EXECUTE ON FUNCTION public.task_create_group(JSONB, INT[]), public.task_group_summary(TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.task_create_group(JSONB, INT[]), public.task_group_summary(TEXT) TO authenticated;
GRANT SELECT (group_no) ON public.tasks TO report_viewer;

-- ---------- Phone notifications ----------
CREATE EXTENSION IF NOT EXISTS pg_net;
CREATE TABLE IF NOT EXISTS public.push_subscriptions (
  id BIGSERIAL PRIMARY KEY, user_id INT NOT NULL REFERENCES public.app_users(id), endpoint TEXT NOT NULL UNIQUE,
  p256dh TEXT NOT NULL, auth TEXT NOT NULL, user_agent TEXT, created_at TIMESTAMPTZ NOT NULL DEFAULT now(), last_used TIMESTAMPTZ);
CREATE INDEX IF NOT EXISTS push_subscriptions_user_idx ON public.push_subscriptions (user_id);
ALTER TABLE public.push_subscriptions ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS own_read ON public.push_subscriptions;
CREATE POLICY own_read ON public.push_subscriptions FOR SELECT TO authenticated USING (user_id = public.app_uid());
REVOKE ALL ON public.push_subscriptions FROM anon;

CREATE OR REPLACE FUNCTION public.push_subscribe(p JSONB, p_ua TEXT DEFAULT NULL) RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE me INT := public.app_uid();
BEGIN
  IF me IS NULL THEN RAISE EXCEPTION 'You are not on the team list'; END IF;
  IF COALESCE(p->>'endpoint','') !~ '^https://' OR p->'keys'->>'p256dh' IS NULL OR p->'keys'->>'auth' IS NULL THEN RAISE EXCEPTION 'Invalid notification subscription'; END IF;
  INSERT INTO public.push_subscriptions (user_id, endpoint, p256dh, auth, user_agent)
  VALUES (me, p->>'endpoint', p->'keys'->>'p256dh', p->'keys'->>'auth', left(p_ua, 300))
  ON CONFLICT (endpoint) DO UPDATE SET user_id = EXCLUDED.user_id, p256dh = EXCLUDED.p256dh, auth = EXCLUDED.auth, user_agent = EXCLUDED.user_agent;
END $$;
CREATE OR REPLACE FUNCTION public.push_unsubscribe(p_endpoint TEXT) RETURNS VOID LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  DELETE FROM public.push_subscriptions WHERE endpoint = p_endpoint AND user_id = public.app_uid() $$;
CREATE OR REPLACE FUNCTION public.push_config() RETURNS JSONB LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object(
    'public_key', (SELECT decrypted_secret FROM vault.decrypted_secrets WHERE name = 'push_vapid_public'),
    'private_key', (SELECT decrypted_secret FROM vault.decrypted_secrets WHERE name = 'push_vapid_private'),
    'hook_secret', (SELECT decrypted_secret FROM vault.decrypted_secrets WHERE name = 'push_hook_secret'),
    'subject', 'https://www.merillife.com') $$;
CREATE OR REPLACE FUNCTION public.push_set_keys(p_public TEXT, p_private TEXT) RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM pg_advisory_xact_lock(hashtext('push_keys'));
  IF EXISTS (SELECT 1 FROM vault.secrets WHERE name = 'push_vapid_private') THEN RETURN FALSE; END IF;
  PERFORM vault.create_secret(p_public, 'push_vapid_public', 'Web push public key');
  PERFORM vault.create_secret(p_private, 'push_vapid_private', 'Web push private key');
  RETURN TRUE;
END $$;
CREATE OR REPLACE FUNCTION public.push_public_key() RETURNS TEXT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT decrypted_secret FROM vault.decrypted_secrets WHERE name = 'push_vapid_public' AND public.app_uid() IS NOT NULL $$;
CREATE OR REPLACE FUNCTION public.push_test() RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE me INT := public.app_uid();
BEGIN
  IF me IS NULL THEN RAISE EXCEPTION 'You are not on the team list'; END IF;
  INSERT INTO public.notifications (user_id, kind, title, body, dedupe_key)
  VALUES (me, 'test', 'Test notification', 'Phone notifications are working for the SleepHealth Portal.', 'test:' || extract(epoch FROM clock_timestamp())::TEXT);
END $$;
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM vault.secrets WHERE name = 'push_hook_secret') THEN
    PERFORM vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex'), 'push_hook_secret', 'Shared secret: notifications trigger -> send-push function');
  END IF;
END $$;
-- Change the project reference in the URL below for a different Supabase project
CREATE OR REPLACE FUNCTION public.notifications_push() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM public.push_subscriptions WHERE user_id = NEW.user_id) THEN
    PERFORM net.http_post(
      url := 'https://lvjlpwgtrqrjevhhqtxl.supabase.co/functions/v1/send-push',
      body := jsonb_build_object('id', NEW.id),
      headers := jsonb_build_object('Content-Type', 'application/json',
        'x-hook-secret', (SELECT decrypted_secret FROM vault.decrypted_secrets WHERE name = 'push_hook_secret')),
      timeout_milliseconds := 5000);
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS notifications_push ON public.notifications;
CREATE TRIGGER notifications_push AFTER INSERT ON public.notifications FOR EACH ROW EXECUTE FUNCTION public.notifications_push();
REVOKE EXECUTE ON FUNCTION public.push_subscribe(JSONB, TEXT), public.push_unsubscribe(TEXT), public.push_config(), public.push_set_keys(TEXT, TEXT),
  public.push_public_key(), public.push_test(), public.notifications_push() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.push_subscribe(JSONB, TEXT), public.push_unsubscribe(TEXT), public.push_public_key(), public.push_test() TO authenticated;
GRANT EXECUTE ON FUNCTION public.push_config(), public.push_set_keys(TEXT, TEXT) TO service_role;
