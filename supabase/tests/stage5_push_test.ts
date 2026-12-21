import { PGlite } from "@electric-sql/pglite";

const read = (name: string) => Deno.readTextFile(new URL(name, import.meta.url));
const teacher = "11111111-1111-4111-8111-111111111111";
const otherTeacher = "22222222-2222-4222-8222-222222222222";
const parentA = "44444444-4444-4444-8444-444444444444";
const parentB = "55555555-5555-4555-8555-555555555555";
function check(condition: unknown, message: string): asserts condition {
  if (!condition) throw new Error(message);
}

Deno.test("stage 5 committed events, multi-child audience, leases and inbox", async (t) => {
  const db = new PGlite();
  await db.waitReady;
  const role = async (name: string, actor?: string, method = "otp") => {
    await db.exec(`reset role; set local role ${name}`);
    await db.query("select set_config('request.jwt.claims',$1,true)", [JSON.stringify({
      role: name, ...(actor ? { sub: actor, amr: [{ method }] } : {}),
    })]);
  };
  const value = async <T>(sql: string, params: unknown[] = []) =>
    (await db.query<{ result: T }>(`select ${sql} result`, params)).rows[0].result;
  const isolated = async (fn: () => Promise<void>) => {
    await db.exec("begin");
    try { await fn(); } finally { await db.exec("rollback"); }
  };
  async function denied(sql: string) {
    await db.exec("savepoint denied");
    let code = "";
    try { await db.exec(sql); } catch (error) { code = (error as { code?: string }).code ?? ""; }
    finally { await db.exec("rollback to savepoint denied; release savepoint denied"); }
    check(code === "42501", `Expected access denial, received ${code}`);
  }
  type Job = { event_id: string; lease_token: string; recipient_external_ids: string[]; event_type: string; status: string };
  const batch = () => value<Job[]>("public.siab_claim_push_batch(30)");
  const finish = (job: Job, outcome: string, seconds = 0) => value<{updated:boolean;status:string}>(
    "public.siab_finish_push_attempt($1,$2,$3,$4,$5,$6,$7)",
    [job.event_id, job.lease_token, outcome, ["accepted","partial"].includes(outcome) ? "77777777-7777-4777-8777-777777777777" : null,
      outcome === "accepted" ? 1 : null, outcome === "retry" ? "provider_http_429" : null, seconds]);
  try {
    await db.exec(await read("./fixture.sql"));
    await db.exec(await read("../migrations/202611260001_access_and_private_storage.sql"));
    await db.exec(await read("../migrations/202611260002_authorized_push_events.sql"));
    await db.exec(await read("./stage3_fixture.sql"));
    await db.exec(await read("../migrations/202611270003_atomic_attendance_and_letters.sql"));
    await db.exec(await read("../migrations/202612210004_preserve_attendance_lateness.sql"));
    await db.exec(await read("../migrations/202612210005_push_delivery_worker.sql"));
    const day = await value<string>("((now() at time zone 'Asia/Jakarta')::date)::text");
    const setup = async () => {
      // Parent A has two children and B shares only the second child.
      await db.exec(`insert into public.siab_wali_students(wali_id,siswa_id) values('${parentA}',9002)`);
      await role("authenticated", parentA);
      const a = await value<string>("public.siab_my_push_identity()");
      await role("authenticated", parentB);
      const b = await value<string>("public.siab_my_push_identity()");
      await db.exec(`reset role; create or replace function siab_private.write_now() returns timestamptz
        language sql volatile set search_path='' as $$select '${day}T00:15:00Z'::timestamptz$$`);
      await role("authenticated", teacher, "password");
      const first = await value<Record<string,unknown>>("public.siab_scan_attendance(9001,'aaaaaaaa-aaaa-4aaa-8aaa-000000000001')");
      const second = await value<Record<string,unknown>>("public.siab_scan_attendance(9002,'aaaaaaaa-aaaa-4aaa-8aaa-000000000002')");
      check(first.success === true && second.success === true, "Synthetic scan failed");
      return { a, b, first, second };
    };
    await t.step("worker sends both children without a mobile delivery request", () => isolated(async () => {
      const {a,b,first,second} = await setup();
      await role("service_role");
      const jobs = await batch();
      check(jobs.length === 2, "Two committed scans should be claimable");
      check(jobs.every((job) => job.recipient_external_ids.includes(a)), "Both children must target parent A");
      check(jobs.filter((job) => job.recipient_external_ids.includes(b)).length === 1, "Parent B must only receive the linked child");
      check(jobs[0].event_id !== jobs[1].event_id, "Children must have separate idempotency keys");
      check((await batch()).length === 0, "Active leases must prevent duplicate claims");
      for (const job of jobs) check((await finish(job,"accepted")).status === "accepted", "Acceptance not persisted");
      check((await value<Job>("public.siab_claim_push_event($1,'attendance',$2)",[teacher,first.attendance_id])).status === "already_accepted", "Staff retry duplicated accepted event");
      await denied(`select public.siab_claim_push_event('${otherTeacher}','attendance',${second.attendance_id})`);
    }));
    await t.step("retry delay and expired leases preserve the UUID and fence old results", () => isolated(async () => {
      await setup();
      await role("service_role");
      const job = (await batch())[0];
      check((await finish(job,"retry",120)).status === "retry_scheduled", "Retry was not scheduled");
      check((await batch()).length === 0, "Retry ignored delay");
      await db.exec("reset role");
      check(await value<boolean>("(select next_attempt_at>clock_timestamp()+interval '110 seconds' from siab_private.push_events where id=$1)",[job.event_id]), "Retry-After ignored");
      await db.query("update siab_private.push_events set next_attempt_at=clock_timestamp()-interval '1 second' where id=$1",[job.event_id]);
      await role("service_role");
      const retry = (await batch())[0];
      check(retry.event_id === job.event_id && retry.lease_token !== job.lease_token, "Retry changed event ID or reused lease");
      check(!(await finish(job,"failed")).updated, "Old lease overwrote new lease");
      await db.exec("reset role");
      await db.query("update siab_private.push_events set lease_until=clock_timestamp()-interval '1 second' where id=$1",[retry.event_id]);
      await role("service_role");
      const recovered = (await batch())[0];
      check(recovered.event_id === job.event_id && recovered.lease_token !== retry.lease_token, "Crash recovery did not fence lease");
      check((await finish(recovered,"partial")).status === "partial", "Partial outcome lost");
      check(!(await finish(retry,"accepted")).updated, "Late result changed terminal partial outcome");
    }));
    await t.step("revoked relations and disabled accounts cannot receive pending events", () => isolated(async () => {
      const {a} = await setup();
      await db.exec(`reset role; delete from public.siab_wali_students where wali_id='${parentA}' and siswa_id=9001;
        update public.siab_wali_accounts set active=false where user_id='${parentB}'`);
      await role("service_role");
      const jobs = await batch();
      check(jobs.length === 1 && jobs[0].recipient_external_ids.join(",") === a, "Revoked or inactive parent was targeted");
      await db.exec("reset role");
      check(await value<number>("(select count(*)::integer from siab_private.push_events where status='no_recipients')") === 1, "Missing audience was not recorded");
      await role("authenticated", parentA);
      await denied("select * from public.siab_child_push_inbox(9001)");
      await role("authenticated", parentB);
      await denied("select * from public.siab_child_push_inbox(9002)");
    }));
    await t.step("letter decisions enter the worker and permanent provider failures terminate", () => isolated(async () => {
      await setup();
      const letter = await value<Record<string,unknown>>("public.siab_decide_letter(1,'ditolak','Synthetic review',1,'aaaaaaaa-aaaa-4aaa-8aaa-000000000003')");
      check(letter.status === "ditolak", "Synthetic letter decision failed");
      await role("service_role");
      const jobs = await batch();
      const letterJob = jobs.find((job) => job.event_type === "letter_decision");
      check(letterJob, "Committed letter decision did not reach worker");
      check((await finish(letterJob,"failed")).status === "failed", "Permanent failure not recorded");
      check((await batch()).length === 0, "Permanent provider failure was retried");
      await db.exec("reset role");
      check(await value<boolean>("(select status='failed' and next_attempt_at is null from siab_private.push_events where id=$1)",[letterJob.event_id]), "Permanent failure retained a retry time");
      await db.exec(await read("../ops/05_stage5_verify.sql"));
    }));
    await t.step("inbox is independent of provider outcome and strictly child scoped", () => isolated(async () => {
      await setup();
      await role("authenticated", parentA);
      const items = async (id: number) => (await db.query<{event:Record<string,unknown>}>(
        "select event from public.siab_child_push_inbox($1) event",[id])).rows.map((row) => row.event);
      const a = await items(9001); const b = await items(9002);
      check(a.length>0 && b.length>0 && a.every((item)=>item.siswa_id===9001) && b.every((item)=>item.siswa_id===9002), "Inbox mixed children or required provider delivery");
      check(a.every((item)=>Object.keys(item).sort().join(",")==="created_at,event_id,event_type,siswa_id"), "Inbox leaked private delivery metadata");
      await denied("select public.siab_claim_push_batch(30)");
      await role("authenticated",parentB);
      await denied("select * from public.siab_child_push_inbox(9001)");
      await role("anon");
      await denied("select * from public.siab_child_push_inbox(9002)");
      await role("service_role");
      await denied("select public.siab_finish_push_event('11111111-1111-4111-8111-111111111111',true,'old')");
    }));
    await t.step("deployment scheduler uses a signature and never embeds the Vault secret", () => isolated(async () => {
      await db.exec(`create schema vault; create schema cron; create schema net; create schema extensions;
        create table vault.decrypted_secrets(name text,decrypted_secret text);
        insert into vault.decrypted_secrets values('siab_push_project_url','https://synthetic.supabase.co'),
          ('siab_push_worker_secret','synthetic-secret-with-at-least-32-characters');
        create table cron.scheduled_job(name text,schedule text,command text);
        create function cron.schedule(text,text,text) returns bigint language sql as $$
          insert into cron.scheduled_job values($1,$2,$3); select 1::bigint $$;
        create table net.synthetic_request(url text,headers jsonb,body jsonb,timeout_ms integer);
        create function net.http_post(url text,headers jsonb,body jsonb,timeout_milliseconds integer)
          returns bigint language sql as $$insert into net.synthetic_request values($1,$2,$3,$4); select 1::bigint$$;
        create function extensions.hmac(text,text,text) returns bytea language sql as $$
          select sha256(convert_to($1||$2||$3,'UTF8')) $$;`);
      // The fixture replaces hosted extensions without running an actual job or HTTP request.
      await db.exec(await read("../ops/05_stage5_schedule.sql"));
      const command = await value<string>("(select command from cron.scheduled_job where name='siab-process-push-stage5' and schedule='* * * * *')");
      check(typeof command === "string" && !command.includes("synthetic-secret-with-at-least-32-characters"), "Cron stored a secret");
      await db.exec(command);
      const captured = await value<Record<string,unknown>>("(select to_jsonb(r) from net.synthetic_request r)");
      const headers = captured.headers as Record<string,string>;
      check(captured.url === "https://synthetic.supabase.co/functions/v1/process-push" &&
        /^\d{10}$/.test(headers["x-siab-timestamp"]) && /^[a-f0-9]{64}$/.test(headers["x-siab-signature"]), "Scheduled request was not signed");
      check(!JSON.stringify(captured).includes("synthetic-secret-with-at-least-32-characters"), "HTTP queue exposed signing secret");
    }));
  } finally { await db.close(); }
});
