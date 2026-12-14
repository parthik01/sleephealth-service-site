// SleepHealth Portal: sends phone (web push) notifications.
// Called by the database trigger on public.notifications with a shared secret.
// On first use it creates the push keys and stores them in the database vault.
// Deploy with JWT verification turned off (the function checks the shared secret itself).
import webpush from "npm:web-push@3.6.7";
import { createClient } from "npm:@supabase/supabase-js@2.45.4";

const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
const json = (b: unknown, status = 200) => new Response(JSON.stringify(b), { status, headers: { "Content-Type": "application/json" } });

let cfg: { public_key: string; private_key: string; hook_secret: string; subject: string } | null = null;
async function loadConfig() {
  if (cfg && cfg.private_key) return cfg;
  let { data, error } = await sb.rpc("push_config");
  if (error) throw error;
  if (!data.private_key) {
    const k = webpush.generateVAPIDKeys();
    const r = await sb.rpc("push_set_keys", { p_public: k.publicKey, p_private: k.privateKey });
    if (r.error) throw r.error;
    ({ data, error } = await sb.rpc("push_config"));
    if (error) throw error;
  }
  cfg = data;
  webpush.setVapidDetails(cfg!.subject, cfg!.public_key, cfg!.private_key);
  return cfg!;
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);
  let body: { id?: number; init?: boolean } = {};
  try { body = await req.json(); } catch { return json({ error: "Bad request" }, 400); }
  try {
    const c = await loadConfig();
    if (body.init) return json({ ok: true, public_key: c.public_key });
    if (req.headers.get("x-hook-secret") !== c.hook_secret) return json({ error: "Forbidden" }, 403);
    if (!Number.isInteger(body.id)) return json({ error: "Missing id" }, 400);

    const { data: n, error } = await sb.from("notifications").select("id,user_id,kind,title,body,link,task_id,tasks(task_no)").eq("id", body.id).maybeSingle();
    if (error) throw error;
    if (!n) return json({ error: "Not found" }, 404);
    const { data: subs, error: e2 } = await sb.from("push_subscriptions").select("id,endpoint,p256dh,auth").eq("user_id", n.user_id);
    if (e2) throw e2;

    const taskNo = (n as any).tasks?.task_no;
    const payload = JSON.stringify({ title: n.title, body: n.body || "Open the SleepHealth Portal for details", url: (n as any).link || (taskNo ? "#task-" + taskNo : "#notifications"), tag: "n" + n.id });
    let sent = 0, removed = 0;
    await Promise.all((subs || []).map(async (s) => {
      try {
        await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, payload, { TTL: 86400, urgency: "high" });
        sent++;
        await sb.from("push_subscriptions").update({ last_used: new Date().toISOString() }).eq("id", s.id);
      } catch (err: any) {
        if (err?.statusCode === 404 || err?.statusCode === 410) { removed++; await sb.from("push_subscriptions").delete().eq("id", s.id); }
        else console.error("push failed", err?.statusCode, err?.body || err?.message);
      }
    }));
    return json({ ok: true, sent, removed });
  } catch (err: any) {
    console.error(err);
    return json({ error: err?.message || String(err) }, 500);
  }
});
