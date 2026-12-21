import { PGlite } from "@electric-sql/pglite";

const read = (name: string) => Deno.readTextFile(new URL(name, import.meta.url));
function check(condition: unknown, message: string): asserts condition {
  if (!condition) throw new Error(message);
}
Deno.test("checkout preserves attendance classification across schedule changes", async (t) => {
  const db = new PGlite();
  await db.waitReady;
  const teacher = "11111111-1111-4111-8111-111111111111";
  const rpc = async (sql: string) => (await db.query<{ result: Record<string, unknown> }>(`select ${sql} result`)).rows[0].result;
  const key = (n: number) => `'aaaaaaaa-aaaa-4aaa-8aaa-${String(n).padStart(12, "0")}'`;
  const clock = (instant: string) => db.exec(`create or replace function siab_private.write_now() returns timestamptz language sql volatile set search_path='' as $$select '${instant}'::timestamptz$$`);
  const role = async () => {
    await db.exec("set local role authenticated");
    await db.query("select set_config('request.jwt.claims',$1,true)", [JSON.stringify({sub: teacher, role:"authenticated", amr:[{method:"password"}]})]);
  };
  try {
    await db.exec(await read("./fixture.sql"));
    await db.exec(await read("../migrations/202611260001_access_and_private_storage.sql"));
    await db.exec(await read("../migrations/202611260002_authorized_push_events.sql"));
    await db.exec(await read("./stage3_fixture.sql"));
    await db.exec(await read("../migrations/202611270003_atomic_attendance_and_letters.sql"));
    await db.exec("update public.absensi set status='pulang',waktu_masuk='07:20',waktu_pulang='14:00' where siswa_id=9001");
    const eventCount = (await db.query<{n:number}>("select count(*)::integer n from siab_private.push_events")).rows[0].n;
    if (Deno.env.get("SIAB_TEST_STAGE4_UNPATCHED") !== "1") {
      await db.exec(await read("../migrations/202612210004_preserve_attendance_lateness.sql"));
    }
    await t.step("legacy checkout has a marked estimated arrival classification", async () => {
      const old = await rpc("(select to_jsonb(a) from public.absensi a where siswa_id=9001)");
      check(old.is_late === true && old.late_minutes === 20 && old.late_estimated === true, "Historical checkout lost late arrival or estimate marker");
      check((await db.query<{n:number}>("select count(*)::integer n from siab_private.push_events")).rows[0].n === eventCount, "Backfill queued a notification");
    });
    if (Deno.env.get("SIAB_TEST_STAGE4_UNPATCHED") === "1") return;
    await t.step("server scan and checkout preserve original lateness despite changed schedule", async () => {
      await db.exec("begin");
      try {
        // Use the real database's school date for dashboard RPC consistency.
        const today = (await db.query<{day_value:string}>("select ((now() at time zone 'Asia/Jakarta')::date)::text as day_value")).rows[0].day_value;
        await clock(`${today}T00:15:00Z`);
        await role();
        const scan = await rpc(`public.siab_scan_attendance(9001,${key(1)})`);
        check(scan.success === true && scan.status === "terlambat", "Check-in must be late");
        await db.exec("reset role; update public.kelas set jam_masuk='08:00' where id=1");
        await clock(`${today}T07:30:00Z`);
        await role();
        const checkout = await rpc(`public.siab_scan_attendance(9001,${key(2)})`);
        check(checkout.success === true && checkout.status === "pulang", "Checkout failed");
        const stored = await rpc(`(select to_jsonb(a) from public.absensi a where id=${Number(checkout.attendance_id)})`);
        check(stored.is_late === true && stored.late_minutes === 15 && stored.late_estimated === false, "Checkout changed historical lateness");
        const dashboard = await rpc(`(select d from public.siab_guru_dashboard('${teacher}') d where d->>'nama_kelas'='9A')`);
        check(dashboard.terlambat === 1 && dashboard.pulang === 1 && dashboard.pulang_terlambat === 1, "Dashboard lost late checkout intersection");
        const detail = await rpc("(select d from public.siab_kelas_today('9A') d where d->>'id'='9001')");
        check(detail.is_late === true && detail.status_absensi === "pulang", "Class list does not match summary");
      } finally { await db.exec("rollback"); }
    });
    await t.step("manual lateness does not invent a scan time or late minute count", async () => {
      await db.exec("begin");
      try {
        const today = (await db.query<{day_value:string}>("select ((now() at time zone 'Asia/Jakarta')::date)::text as day_value")).rows[0].day_value;
        await role();
        const result = await rpc(`public.siab_record_attendance(9001,'${today}','terlambat',null,null,${key(3)})`);
        check(result.is_late === true && result.late_minutes === null && result.waktu_masuk === null, "Manual lateness must not fabricate scan data");
      } finally { await db.exec("rollback"); }
    });
  } finally { await db.close(); }
});
