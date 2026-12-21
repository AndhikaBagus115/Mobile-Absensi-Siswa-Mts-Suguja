import { createProcessPushHandler } from "./handler.ts";

Deno.serve(createProcessPushHandler({
  projectUrl: (Deno.env.get("SUPABASE_URL") ?? "").replace(/\/$/, ""),
  anonKey: Deno.env.get("SUPABASE_ANON_KEY") ?? "",
  serviceRoleKey: Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "",
  appId: Deno.env.get("ONESIGNAL_APP_ID") ?? "",
  restKey: Deno.env.get("ONESIGNAL_REST_API_KEY") ?? "",
}, Deno.env.get("SIAB_PUSH_WORKER_SECRET") ?? ""));
