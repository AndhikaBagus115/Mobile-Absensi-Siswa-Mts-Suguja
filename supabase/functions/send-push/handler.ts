import { createPushRpc, deliverPushJob, object, RequestFailure, uuid, type PushConfig } from "../_shared/push_delivery.ts";
export type { PushConfig } from "../_shared/push_delivery.ts";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Cache-Control": "no-store",
};
const json = (status: number, body: Record<string, unknown>) => new Response(
  JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } },
);

async function boundedJson(req: Request): Promise<Record<string, unknown>> {
  const limit = 1024;
  if (Number(req.headers.get("content-length")) > limit) {
    throw new RequestFailure(413, "payload_too_large");
  }
  const reader = req.body?.getReader();
  if (!reader) throw new RequestFailure(400, "invalid_payload");
  const chunks: Uint8Array[] = [];
  let bytes = 0;
  while (true) {
    const next = await reader.read();
    if (next.done) break;
    bytes += next.value.byteLength;
    if (bytes > limit) {
      await reader.cancel();
      throw new RequestFailure(413, "payload_too_large");
    }
    chunks.push(next.value);
  }
  const merged = new Uint8Array(bytes);
  let offset = 0;
  for (const chunk of chunks) { merged.set(chunk, offset); offset += chunk.length; }
  try {
    const value = object(JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(merged)));
    if (!value) throw new Error();
    return value;
  } catch { throw new RequestFailure(400, "invalid_payload"); }
}

export function createSendPushHandler(config: PushConfig, fetcher: typeof fetch = fetch) {
  const rpc = createPushRpc(config, fetcher);
  return async (req: Request): Promise<Response> => {
    if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
    if (req.method !== "POST") return json(405, { error: "method_not_allowed" });
    const authorization = req.headers.get("authorization") ?? "";
    if (authorization.length > 8192 || !/^Bearer [A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/i.test(authorization)) {
      return json(401, { error: "authentication_required" });
    }
    try {
      if (!Object.values(config).every((value) => value.length > 0)) {
        throw new RequestFailure(503, "service_unavailable");
      }
      if (req.headers.get("content-type")?.split(";")[0].trim().toLowerCase() !== "application/json") {
        throw new RequestFailure(415, "json_required");
      }
      const input = await boundedJson(req);
      if (Object.keys(input).sort().join(",") !== "event_type,record_id" ||
          typeof input.event_type !== "string" ||
          !["attendance", "letter_decision"].includes(input.event_type) ||
          !Number.isSafeInteger(input.record_id) || Number(input.record_id) <= 0) {
        throw new RequestFailure(400, "invalid_payload");
      }
      const auth = await fetcher(`${config.projectUrl}/auth/v1/user`, {
        headers: { apikey: config.anonKey, Authorization: authorization },
        signal: AbortSignal.timeout(5000),
      });
      const user = object(await auth.json().catch(() => null));
      if (!auth.ok || typeof user?.id !== "string" || !uuid.test(user.id) || user.is_anonymous === true) {
        throw new RequestFailure(401, "invalid_session");
      }
      const job = object(await rpc("siab_claim_push_event", {
        p_actor_id: user.id, p_event_type: input.event_type, p_record_id: input.record_id,
      }));
      if (job?.status === "already_accepted") return json(200, { accepted: true, status: "already_accepted" });
      if (job?.status === "in_progress" || job?.status === "no_recipients" ||
          job?.status === "partial" || job?.status === "retry_scheduled") {
        return json(202, { accepted: false, status: job.status });
      }
      if (job?.status === "no_event") return json(409, { accepted: false, status: "event_unavailable" });
      if (job?.status === "expired" || job?.status === "superseded" || job?.status === "failed") {
        return json(409, { accepted: false, status: job.status });
      }
      const status = await deliverPushJob(config, fetcher, job);
      return json(status === "accepted" ? 200 : status === "failed" ? 502 : 202,
        { accepted: status === "accepted", status });
    } catch (error) {
      return error instanceof RequestFailure
        ? json(error.status, { error: error.code })
        : json(502, { error: "delivery_unavailable" });
    }
  };
}
