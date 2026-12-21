export interface PushConfig {
  projectUrl: string;
  anonKey: string;
  serviceRoleKey: string;
  appId: string;
  restKey: string;
}

export const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export const object = (value: unknown): Record<string, unknown> | null =>
  value !== null && typeof value === "object" && !Array.isArray(value)
    ? value as Record<string, unknown> : null;

export class RequestFailure extends Error {
  constructor(readonly status: number, readonly code: string) { super(code); }
}

export function createPushRpc(config: PushConfig, fetcher: typeof fetch) {
  return async (name: string, body: Record<string, unknown>) => {
    const response = await fetcher(`${config.projectUrl}/rest/v1/rpc/${name}`, {
      method: "POST", signal: AbortSignal.timeout(7000),
      headers: { apikey: config.serviceRoleKey,
        Authorization: `Bearer ${config.serviceRoleKey}`, "Content-Type": "application/json" },
      body: JSON.stringify(body),
    });
    const data = await response.json().catch(() => null);
    if (!response.ok) {
      const error = object(data);
      if (error?.message === "RATE_LIMITED") throw new RequestFailure(429, "rate_limited");
      if (error?.code === "42501") throw new RequestFailure(403, "not_authorized");
      throw new RequestFailure(503, "event_service_unavailable");
    }
    return data;
  };
}

type Outcome = "accepted" | "partial" | "no_recipients" | "retry" | "failed";
type DispatchStatus = Exclude<Outcome, "retry"> | "retry_scheduled";
interface ProviderResult {
  status: Outcome;
  providerId: string | null;
  recipients: number | null;
  error: string | null;
  retrySeconds: number;
}

function retryDelay(header: string | null): number {
  if (!header) return 0;
  const seconds = /^\d+$/.test(header) ? Number(header) : (Date.parse(header) - Date.now()) / 1000;
  return Number.isFinite(seconds) ? Math.min(86400, Math.max(0, Math.ceil(seconds))) : 0;
}

function hasErrors(errors: unknown): boolean {
  if (errors == null) return false;
  if (Array.isArray(errors)) return errors.length > 0;
  if (typeof errors === "object") return Object.keys(errors).length > 0;
  return Boolean(errors);
}

async function providerResult(response: Response): Promise<ProviderResult> {
  const receipt = object(await response.json().catch(() => null));
  const recipients = typeof receipt?.recipients === "number" &&
    Number.isSafeInteger(receipt.recipients) && receipt.recipients >= 0 && receipt.recipients <= 2147483647
    ? receipt.recipients : null;
  const providerId = typeof receipt?.id === "string" && uuid.test(receipt.id) ? receipt.id : null;
  const result = (status: Outcome, error: string | null, delay = 0): ProviderResult => ({
    status, providerId, recipients, error, retrySeconds: delay,
  });
  if (response.status === 429 || response.status === 408 || response.status >= 500) {
    return result("retry", `provider_http_${response.status}`, retryDelay(response.headers.get("Retry-After")));
  }
  if (!response.ok) return result("failed", `provider_http_${response.status}`);
  // OneSignal can create a message without returning a recipient count. An ID
  // represents provider acceptance; it does not establish device delivery.
  if (recipients === 0 || receipt?.id === "") return result("no_recipients", "provider_no_recipients");
  if (providerId) {
    if (receipt?.recipients !== undefined && recipients === null) {
      return result("partial", "invalid_recipient_count");
    }
    return hasErrors(receipt?.errors) ? result("partial", "provider_partial") : result("accepted", null);
  }
  return result("retry", "invalid_provider_response");
}

export async function deliverPushJob(config: PushConfig, fetcher: typeof fetch, raw: unknown): Promise<DispatchStatus> {
  const job = object(raw);
  const recipients = job?.recipient_external_ids;
  if (job?.status !== "ready" || typeof job.event_id !== "string" || !uuid.test(job.event_id) ||
      typeof job.lease_token !== "string" || !uuid.test(job.lease_token) ||
      (job.event_type !== "attendance" && job.event_type !== "letter_decision") ||
      !Array.isArray(recipients) || recipients.length < 1 || recipients.length > 2000 ||
      !recipients.every((id) => typeof id === "string" && /^[a-f0-9]{64}$/.test(id))) {
    throw new RequestFailure(502, "invalid_event");
  }
  const key = config.restKey.trim();
  const keyHeader = /^(Key|Basic) /.test(key) ? key : `${key.startsWith("os_v2_") ? "Key" : "Basic"} ${key}`;
  let result: ProviderResult;
  try {
    const provider = await fetcher("https://api.onesignal.com/notifications", {
      method: "POST", signal: AbortSignal.timeout(10000),
      headers: { "Content-Type": "application/json", Authorization: keyHeader },
      body: JSON.stringify({
        app_id: config.appId, target_channel: "push", idempotency_key: job.event_id,
        include_aliases: { external_id: [...new Set(recipients)] },
        headings: { en: "Pemberitahuan sekolah" },
        contents: { en: "Buka aplikasi untuk melihat informasi terbaru ananda." },
        data: { type: "siab_event", event_id: job.event_id },
        ttl: 86400,
      }),
    });
    result = await providerResult(provider);
  } catch {
    result = { status: "retry", providerId: null, recipients: null,
      error: "provider_unavailable", retrySeconds: 0 };
  }
  const rpc = createPushRpc(config, fetcher);
  const finished = await rpc("siab_finish_push_attempt", {
    p_event_id: job.event_id, p_lease_token: job.lease_token, p_outcome: result.status,
    p_provider_id: result.providerId, p_provider_recipients: result.recipients,
    p_error_code: result.error, p_retry_seconds: result.retrySeconds,
  });
  // If acknowledgement is lost, a later lease retries with the same event UUID.
  const completion = object(finished);
  if (completion?.updated !== true || !["accepted", "partial", "no_recipients", "retry_scheduled", "failed"].includes(String(completion.status))) {
    throw new RequestFailure(503, "event_completion_unavailable");
  }
  return completion.status as DispatchStatus;
}
