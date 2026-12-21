import { createPushRpc, deliverPushJob, type PushConfig } from "../_shared/push_delivery.ts";

const json = (status: number, body: Record<string, unknown>) => new Response(JSON.stringify(body), {
  status, headers: { "Content-Type": "application/json", "Cache-Control": "no-store" },
});

// The cron invocation signs a timestamp using a dedicated Vault secret. The
// queued pg_net request contains only the signature, never the signing secret.
async function authorized(req: Request, secret: string, now: number): Promise<boolean> {
  const timestamp = req.headers.get("x-siab-timestamp") ?? "";
  const signature = req.headers.get("x-siab-signature") ?? "";
  if (secret.length < 32 || !/^\d{10}$/.test(timestamp) || !/^[a-f0-9]{64}$/.test(signature) ||
      Math.abs(now / 1000 - Number(timestamp)) > 300) return false;
  const encoder = new TextEncoder();
  const key = await crypto.subtle.importKey("raw", encoder.encode(secret),
    { name: "HMAC", hash: "SHA-256" }, false, ["verify"]);
  const bytes = Uint8Array.from(signature.match(/../g)!, (value) => parseInt(value, 16));
  return await crypto.subtle.verify("HMAC", key, bytes, encoder.encode(`siab-push-worker:${timestamp}`));
}

export function createProcessPushHandler(config: PushConfig, secret: string,
  fetcher: typeof fetch = fetch, now: () => number = Date.now) {
  const rpc = createPushRpc(config, fetcher);
  return async (req: Request): Promise<Response> => {
    if (req.method !== "POST") return json(405, { error: "method_not_allowed" });
    if (!await authorized(req, secret, now())) return json(401, { error: "worker_authentication_required" });
    if (!Object.values(config).every((value) => value.trim().length > 0)) {
      return json(503, { error: "service_unavailable" });
    }
    try {
      const jobs = await rpc("siab_claim_push_batch", { p_limit: 50 });
      if (!Array.isArray(jobs) || jobs.length > 50) return json(502, { error: "invalid_batch" });
      const counts: Record<string, number> = {};
      // Limit concurrent provider calls. Each job has its own fenced lease and
      // idempotency key, so one outage or malformed job cannot abort the batch.
      for (let offset = 0; offset < jobs.length; offset += 10) {
        const results = await Promise.allSettled(jobs.slice(offset, offset + 10)
          .map((job) => deliverPushJob(config, fetcher, job)));
        for (const result of results) {
          const status = result.status === "fulfilled" ? result.value : "completion_unavailable";
          counts[status] = (counts[status] ?? 0) + 1;
        }
      }
      return json(200, { claimed: jobs.length, outcomes: counts });
    } catch {
      return json(503, { error: "worker_unavailable" });
    }
  };
}
