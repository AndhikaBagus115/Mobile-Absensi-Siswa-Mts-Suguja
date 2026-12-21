import { createProcessPushHandler } from "../functions/process-push/handler.ts";
import type { PushConfig } from "../functions/_shared/push_delivery.ts";

const config: PushConfig = { projectUrl: "https://project.invalid", anonKey: "test-public",
  serviceRoleKey: "test-service", appId: "test-app", restKey: "os_v2_test-key" };
const secret = "synthetic-worker-secret-32-characters-only";
const now = 1797854400000;
const eventId = "11111111-1111-4111-8111-111111111111";
const lease = "22222222-2222-4222-8222-222222222222";
function check(condition: unknown, message: string): asserts condition {
  if (!condition) throw new Error(message);
}
async function signedRequest(offset = 0, signingSecret = secret) {
  const timestamp = String(Math.floor(now / 1000) + offset);
  const encoder = new TextEncoder();
  const key = await crypto.subtle.importKey("raw",encoder.encode(signingSecret),{name:"HMAC",hash:"SHA-256"},false,["sign"]);
  const signature = new Uint8Array(await crypto.subtle.sign("HMAC",key,encoder.encode(`siab-push-worker:${timestamp}`)));
  return new Request("https://function.invalid/process-push", { method:"POST", headers:{
    "x-siab-timestamp":timestamp,
    "x-siab-signature":Array.from(signature,byte=>byte.toString(16).padStart(2,"0")).join(""),
  }});
}
Deno.test("scheduled worker requires a fresh valid signature and handles batches", async () => {
  const calls: {url:string; body:Record<string,unknown>}[]=[];
  const fetcher: typeof fetch = async (input,init) => {
    const url=String(input); const body=JSON.parse(String(init?.body ?? "{}"));
    calls.push({url,body});
    if (url.endsWith("/siab_claim_push_batch")) return Response.json([
      {status:"ready",event_type:"attendance",event_id:eventId,lease_token:lease,recipient_external_ids:["a".repeat(64)]},
      {status:"ready",event_type:"letter_decision",event_id:"33333333-3333-4333-8333-333333333333",lease_token:lease,recipient_external_ids:["b".repeat(64)]},
    ]);
    if (url.includes("api.onesignal.com")) {
      if (body.idempotency_key===eventId) return Response.json({id:"44444444-4444-4444-8444-444444444444"});
      return Response.json({}, {status:429,headers:{"Retry-After":"90"}});
    }
    if (url.endsWith("/siab_finish_push_attempt")) return Response.json({updated:true,status:body.p_outcome==="retry"?"retry_scheduled":body.p_outcome});
    throw new Error("Unexpected endpoint");
  };
  const handler=createProcessPushHandler(config,secret,fetcher,()=>now);
  check((await handler(new Request("https://function.invalid",{method:"POST"}))).status===401,"Unsigned worker request accepted");
  check((await handler(await signedRequest(-301))).status===401,"Expired signature accepted");
  check((await handler(await signedRequest(0,"wrong-secret"))).status===401,"Forgery accepted");
  check(calls.length===0,"Unauthorized requests reached backend");
  const response=await handler(await signedRequest());
  const body=await response.json();
  check(response.status===200 && body.claimed===2 && body.outcomes.accepted===1 && body.outcomes.retry_scheduled===1,"Batch outcomes incorrect");
  check(calls.filter(call=>call.url.endsWith("/siab_finish_push_attempt")).length===2,"Batch did not finish both leases");
  check(!JSON.stringify(body).includes(eventId),"Worker exposed event identifiers");
});
