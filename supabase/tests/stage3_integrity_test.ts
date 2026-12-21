import { PGlite } from "@electric-sql/pglite";

const ids = {
  teacher: "11111111-1111-4111-8111-111111111111",
  otherTeacher: "22222222-2222-4222-8222-222222222222",
  admin: "33333333-3333-4333-8333-333333333333",
  parent: "44444444-4444-4444-8444-444444444444",
  otherParent: "55555555-5555-4555-8555-555555555555",
};
function check(value: unknown, message = "Stage 3 integrity assertion failed"): asserts value {
  if (!value) throw new Error(message);
}
const file = (name: string) => Deno.readTextFile(new URL(name, import.meta.url));

Deno.test("stage 3 server authority and atomic school writes", async (t) => {
  const db = new PGlite();
  await db.waitReady;
  let sequence = 0;
  const key = () => `aaaaaaaa-aaaa-4aaa-8aaa-${(++sequence).toString().padStart(12, "0")}`;
  const role = async (actor?: string) => {
    await db.exec(actor ? "set local role authenticated" : "reset role");
    await db.query("select set_config('request.jwt.claims',$1,true)", [JSON.stringify(actor
      ? { sub: actor, role: "authenticated", amr: [{ method: actor === ids.parent || actor === ids.otherParent ? "otp" : "password" }] }
      : {})]);
  };
  const clock = (instant: string) => db.exec(`create or replace function siab_private.write_now()
    returns timestamptz language sql volatile set search_path='' as $$select '${instant}'::timestamptz$$`);
  const isolated = async (fn: () => Promise<void>) => {
    await db.exec("begin");
    try {
      if (Deno.env.get("SIAB_TEST_STAGE3_UNPATCHED") !== "1") await clock("2026-11-25T00:30:00Z");
      await fn();
    } finally { await db.exec("rollback"); }
  };
  const rpc = async (query: string, params: (string | number | null)[] = []) =>
    (await db.query<{ result: Record<string, unknown> }>(`select ${query} result`, params)).rows[0].result;
  const count = async (query: string) =>
    (await db.query<{ n: number }>(`select count(*)::integer n from (${query}) rows`)).rows[0].n;
  const rejected = async (query: string, params: (string | number | null)[] = [], code = "P0001", message?: string) => {
    await db.exec("savepoint expected_failure");
    let error: { code?: string; message?: string } | undefined;
    try { await db.query(query, params); } catch (caught) { error = caught as typeof error; }
    await db.exec("rollback to expected_failure; release expected_failure");
    check(error?.code === code && (!message || error?.message === message),
      `Expected ${code}/${message ?? "denial"}, got ${error?.code}/${error?.message}`);
  };
  const scan = (student: number, request = key()) => rpc("public.siab_scan_attendance($1,$2)", [student, request]);
  const manual = (student: number, date: string, status: string, path: string | null = null, request = key()) =>
    rpc("public.siab_record_attendance($1,$2,$3,$4,$5,$6)", [student, date, status, "Catatan uji", path, request]);
  const submit = (student: number, start = "2026-11-25", end: string | null = null, path: string | null = null,
    request = key(), kind = "izin") => rpc("public.siab_submit_letter($1,$2,$3,$4,$5,$6,$7)",
      [student, kind, start, end, "Alasan pengujian yang tersimpan", path, request]);
  const decide = (letter: number, decision = "disetujui", version = 1, request = key()) =>
    rpc("public.siab_decide_letter($1,$2,$3,$4,$5)", [letter, decision, "Catatan reviewer", version, request]);
  try {
    await db.exec(await file("./fixture.sql"));
    // Simulate a URL that predates the stage 2 path guard, without weakening it.
    await db.exec("insert into public.surat(id,siswa_id,tanggal,file_url,status,jenis) values(89,9001,'2026-10-01','https://test.invalid/storage/v1/object/public/surat_keterangan/9001/staff-committed.jpg','menunggu','izin')");
    await db.exec(await file("../migrations/202611260001_access_and_private_storage.sql"));
    await db.exec(await file("../migrations/202611260002_authorized_push_events.sql"));
    await db.exec(await file("./stage3_fixture.sql"));
    if (Deno.env.get("SIAB_TEST_STAGE3_UNPATCHED") !== "1") {
      await db.exec(await file("../migrations/202611270003_atomic_attendance_and_letters.sql"));
    }
    await t.step("legacy direct writes cannot forge status, actor, time or reviewer", () => isolated(async () => {
      await role(ids.teacher);
      const columnGrant = (await db.query<{ allowed: boolean }>(
        "select has_column_privilege('authenticated','public.absensi','status','UPDATE') allowed",
      )).rows[0];
      check(!columnGrant.allowed, "A legacy column grant must not bypass the RPC");
      await rejected("update public.absensi set status='alfa' where id=1", [], "42501");
      await rejected("update public.surat set status='disetujui' where id=1", [], "42501");
      await rejected("delete from public.surat where id=1", [], "42501");
    }));
    if (Deno.env.get("SIAB_TEST_STAGE3_UNPATCHED") === "1") return;

    await t.step("scan uses a server instant and Jakarta date across a UTC date boundary", () => isolated(async () => {
      await clock("2026-11-25T18:30:00Z");
      await role(ids.teacher);
      const result = await scan(9001);
      check(result.success === true && result.school_date === "2026-11-26");
      check(result.school_time === "01:30:00" && result.recorded_at === "2026-11-25T18:30:00.000000Z");
      check(result.status === "hadir" && result.is_check_in === true);
      await role();
      const row = (await db.query<{ actor: string; instant: string; date: string }>(
        "select updated_by actor,siab_private.utc_text(updated_at) instant,tanggal::text date from public.absensi where id=$1",
        [result.attendance_id])).rows[0];
      check(row.actor === ids.teacher && row.instant === result.recorded_at && row.date === result.school_date);
    }));
    await t.step("replaying a scan cannot turn check-in into checkout or duplicate the audit", () => isolated(async () => {
      await role(ids.teacher);
      const request = key();
      const first = await scan(9001, request);
      const replay = await scan(9001, request);
      check(first.success === true && first.status === "terlambat" && first.late_minutes === 30);
      check(replay.duplicate === true && replay.attendance_id === first.attendance_id && replay.is_check_in === true);
      const immediate = await scan(9001);
      check(immediate.success === false && immediate.reason === "SCAN_TOO_SOON");
      check(immediate.message === "Tunggu setidaknya 60 detik setelah presensi masuk.");
      check(immediate.recorded_at && immediate.school_date && immediate.school_time && immediate.duplicate === false);
      await role();
      check(await count("select * from siab_private.school_write_audit where operation='scan'") === 1);
      await clock("2026-11-25T07:00:01Z");
      await role(ids.teacher);
      const checkout = await scan(9001);
      check(checkout.success === true && checkout.status === "pulang" && checkout.is_check_in === false);
      check((await scan(9001)).reason === "ALREADY_CHECKED_OUT");
    }));
    await t.step("checkout respects the server schedule and minimum interval", () => isolated(async () => {
      await role(ids.teacher);
      await scan(9001);
      await role();
      await clock("2026-11-25T01:30:00Z");
      await role(ids.teacher);
      check((await scan(9001)).reason === "BEFORE_CHECKOUT_TIME");
      await role();
      await db.exec("update public.kelas set jam_masuk=null where id=1");
      await role(ids.teacher);
      await rejected("select public.siab_scan_attendance(9002,$1)", [key()], "P0001", "SCHEDULE_UNAVAILABLE");
    }));
    await t.step("parent and out-of-class scanner/manual calls fail before mutation", () => isolated(async () => {
      await role(ids.parent);
      await rejected("select public.siab_scan_attendance(9001,$1)", [key()], "42501");
      await rejected("select public.siab_record_attendance(9001,'2026-11-25','hadir',null,null,$1)", [key()], "42501");
      await role(ids.otherTeacher);
      await rejected("select public.siab_scan_attendance(9001,$1)", [key()], "42501");
      await rejected("select public.siab_record_attendance(9001,'2026-11-25','hadir',null,null,$1)", [key()], "42501");
    }));
    await t.step("inactive students retain history but all four write paths reject them", () => isolated(async () => {
      await role(ids.parent);
      const letter = await submit(9001);
      await role();
      await db.exec("update public.siswa set status='lulus' where id=9001");
      await role(ids.parent);
      check(await count("select * from public.surat where siswa_id=9001") >= 1);
      const historicalChild = await rpc("(select c from public.siab_my_children() c where c->>'id'='9001')");
      check(historicalChild.status === "lulus");
      await rejected("select public.siab_submit_letter(9001,'izin','2026-11-25',null,'uji',null,$1)", [key()], "P0001", "STUDENT_INACTIVE");
      await role(ids.teacher);
      await rejected("select public.siab_scan_attendance(9001,$1)", [key()], "P0001", "STUDENT_INACTIVE");
      await rejected("select public.siab_record_attendance(9001,'2026-11-25','hadir',null,null,$1)", [key()], "P0001", "STUDENT_INACTIVE");
      await rejected("select public.siab_decide_letter($1,'ditolak','uji',1,$2)", [Number(letter.id), key()], "P0001", "STUDENT_INACTIVE");
      const dashboard = await rpc(`(select d from public.siab_guru_dashboard('${ids.teacher}') d where d->>'nama_kelas'='9A')`);
      check(dashboard.total_siswa === 1);
      check(await count("select * from public.siab_kelas_today('9A')") === 1);
    }));
    await t.step("manual writes stamp the real actor and cannot create future attendance", () => isolated(async () => {
      await role(ids.teacher);
      const result = await manual(9001, "2026-11-25", "hadir");
      check(result.success === true && result.source === "manual" && result.updated_by === ids.teacher);
      check(result.waktu_masuk === null && result.waktu_pulang === null);
      check(result.recorded_at === "2026-11-25T00:30:00.000000Z");
      await rejected("select public.siab_record_attendance(9001,'2026-11-26','hadir',null,null,$1)", [key()], "22023", "DATE_OUT_OF_RANGE");
      await rejected("select public.siab_record_attendance(9001,'2026-11-25','pulang',null,null,$1)", [key()], "22023");
    }));
    await t.step("manual absence cannot erase scanned attendance", () => isolated(async () => {
      await role(ids.teacher);
      const first = await scan(9001);
      await rejected("select public.siab_record_attendance(9001,'2026-11-25','alfa',null,null,$1)", [key()], "P0001", "ATTENDANCE_CONFLICT");
      const current = await rpc("(select to_jsonb(a) from public.absensi a where id=$1)", [Number(first.attendance_id)]);
      check(current.status === "terlambat" && current.waktu_masuk === "07:30:00");
    }));
    await t.step("manual document and attendance roll back together on a later write failure", () => isolated(async () => {
      await db.exec(`insert into storage.objects(bucket_id,name,owner_id) values
        ('surat_keterangan','9001/manual.jpg','${ids.teacher}');
        create function siab_private.stage3_test_failure() returns trigger language plpgsql as $$begin
          raise exception using errcode='P0001',message='INJECTED_WRITE_FAILURE'; end$$;
        create trigger stage3_test_fail before insert on public.absensi for each row execute function siab_private.stage3_test_failure()`);
      const lettersBefore = await count("select * from public.surat");
      const eventsBefore = await count("select * from siab_private.push_events");
      await role(ids.teacher);
      await rejected("select public.siab_record_attendance(9001,'2026-11-25','sakit','uji','9001/manual.jpg',$1)", [key()], "P0001", "INJECTED_WRITE_FAILURE");
      await role();
      check(await count("select * from public.surat") === lettersBefore);
      check(await count("select * from siab_private.push_events") === eventsBefore);
      check(await count("select * from siab_private.school_write_audit") === 0);
      check(await count("select * from siab_private.operation_receipts") === 0);
    }));
    await t.step("submission preserves the date range, reason and attachment in the stored row", () => isolated(async () => {
      await role(ids.parent);
      const result = await submit(9001, "2026-11-25", "2026-11-27", "9001/bukti.jpg", key(), "sakit");
      check(Number(result.id) > 0 && result.status === "menunggu" && result.version === 1);
      check(result.tanggal_selesai === "2026-11-27" && result.keterangan === "Alasan pengujian yang tersimpan");
      check(result.file_url === "9001/bukti.jpg" && result.reviewed_by === null && result.reviewed_at === null);
      const row = await rpc("(select to_jsonb(l) from public.surat l where id=$1)", [Number(result.id)]);
      check(row.keterangan === result.keterangan && row.tanggal_selesai === result.tanggal_selesai);
    }));
    await t.step("failed uploads, cross-family paths and invalid dates never fall back to partial inserts", () => isolated(async () => {
      const before = await count("select * from public.surat");
      await role(ids.parent);
      await rejected("select public.siab_submit_letter(9001,'sakit','2026-11-25',null,'uji',null,$1)", [key()], "22023", "DOCUMENT_REQUIRED");
      await rejected("select public.siab_submit_letter(9001,'sakit','2026-11-25',null,'uji','9001/missing.jpg',$1)", [key()], "42501", "DOCUMENT_NOT_FOUND");
      await rejected("select public.siab_submit_letter(9001,'sakit','2026-11-25',null,'uji','9002/bukti.jpg',$1)", [key()], "22023");
      await rejected("select public.siab_submit_letter(9002,'izin','2026-11-25',null,'uji',null,$1)", [key()], "42501");
      await rejected("select public.siab_submit_letter(9001,'izin','2026-11-17',null,'uji',null,$1)", [key()], "22023", "DATE_OUT_OF_RANGE");
      await rejected("select public.siab_submit_letter(9001,'izin','2026-11-25','2026-11-24','uji',null,$1)", [key()], "22023", "INVALID_DATE_RANGE");
      await rejected("select public.siab_submit_letter(9001,'izin','2026-11-25','2026-12-26','uji',null,$1)", [key()], "22023", "INVALID_DATE_RANGE");
      await role();
      check(await count("select * from public.surat") === before);
    }));
    await t.step("a conflict on day two rolls back approval, all days, audit and outbox", () => isolated(async () => {
      await role(ids.parent);
      const letter = await submit(9001, "2026-11-26", "2026-11-27");
      await role();
      await db.exec("insert into public.absensi(siswa_id,tanggal,status,waktu_masuk) values(9001,'2026-11-27','hadir','07:00')");
      const eventsBefore = await count("select * from siab_private.push_events");
      const auditBefore = await count("select * from siab_private.school_write_audit");
      await role(ids.teacher);
      await rejected("select public.siab_decide_letter($1,'disetujui','uji',1,$2)", [Number(letter.id), key()], "P0001", "ATTENDANCE_CONFLICT");
      check(await count("select * from public.absensi where siswa_id=9001 and tanggal='2026-11-26'") === 0);
      const stored = await rpc("(select to_jsonb(l) from public.surat l where id=$1)", [Number(letter.id)]);
      check(stored.status === "menunggu" && stored.version === 1 && stored.reviewed_by === null);
      await role();
      check(await count("select * from siab_private.push_events") === eventsBefore);
      check(await count("select * from siab_private.school_write_audit") === auditBefore);
    }));
    await t.step("approval records reviewer, version and all non-Sunday days atomically", () => isolated(async () => {
      await role(ids.parent);
      const letter = await submit(9001, "2026-11-28", "2026-11-30");
      await role(ids.teacher);
      const request = key();
      const approved = await decide(Number(letter.id), "disetujui", 1, request);
      check(approved.status === "disetujui" && approved.version === 2 && approved.reviewed_by === ids.teacher);
      check(approved.reviewed_at === "2026-11-25T00:30:00+00:00");
      check(await count(`select * from public.absensi where surat_id=${letter.id}`) === 2);
      check(await count("select * from public.absensi where siswa_id=9001 and tanggal='2026-11-29'") === 0);
      const replay = await decide(Number(letter.id), "disetujui", 1, request);
      check(replay.duplicate === true && replay.version === 2);
      await rejected("select public.siab_decide_letter($1,'ditolak','uji',1,$2)", [Number(letter.id), key()], "P0001", "LETTER_ALREADY_DECIDED");
    }));
    await t.step("rejection writes an auditable decision and never invents alfa attendance", () => isolated(async () => {
      await role(ids.parent);
      const letter = await submit(9001, "2026-11-28", "2026-11-30");
      const before = await count("select * from public.absensi where siswa_id=9001");
      await role(ids.teacher);
      const result = await decide(Number(letter.id), "ditolak");
      check(result.status === "ditolak" && result.reviewed_by === ids.teacher && result.version === 2);
      check(await count("select * from public.absensi where siswa_id=9001") === before);
      await role();
      check(await count("select * from siab_private.school_write_audit where operation='decide_letter'") === 1);
    }));
    await t.step("a stale version, foreign reviewer or changed request payload is denied", () => isolated(async () => {
      await role(ids.parent);
      const letter = await submit(9001);
      await role(ids.otherTeacher);
      await rejected("select public.siab_decide_letter($1,'ditolak','uji',1,$2)", [Number(letter.id), key()], "42501");
      await role(ids.teacher);
      await rejected("select public.siab_decide_letter($1,'ditolak','uji',99,$2)", [Number(letter.id), key()], "P0001", "VERSION_CONFLICT");
      const request = key();
      await decide(Number(letter.id), "ditolak", 1, request);
      await rejected("select public.siab_decide_letter($1,'disetujui','Catatan reviewer',1,$2)", [Number(letter.id), request], "P0001", "REQUEST_CONFLICT");
    }));
    await t.step("authorization and active status are checked before idempotent replay", () => isolated(async () => {
      await role(ids.teacher);
      const request = key();
      await scan(9001, request);
      await role();
      await db.exec("update public.guru set kelas_diampu='{}' where id='11111111-1111-4111-8111-111111111111'");
      await role(ids.teacher);
      await rejected("select public.siab_scan_attendance(9001,$1)", [request], "42501");
      await role();
      await db.exec("set local role anon");
      await rejected("select public.siab_scan_attendance(9001,$1)", [request], "42501");
    }));
    await t.step("cleanup may remove only owned unreferenced objects, including after an uncertain commit", () => isolated(async () => {
      await db.exec(`insert into storage.objects(bucket_id,name,owner_id) values
        ('surat_keterangan','9001/orphan.jpg','${ids.parent}'),
        ('surat_keterangan','9001/foreign-owner.jpg','${ids.otherParent}'),
        ('surat_keterangan','9001/committed.jpg','${ids.parent}'),
        ('surat_keterangan','9001/staff-committed.jpg','${ids.teacher}')`);
      await role(ids.parent);
      await submit(9001, "2026-11-25", null, "9001/committed.jpg");
      await db.exec("delete from storage.objects where bucket_id='surat_keterangan' and name='9001/orphan.jpg'");
      await db.exec("delete from storage.objects where bucket_id='surat_keterangan' and name in ('9001/foreign-owner.jpg','9001/committed.jpg','9001/bukti.jpg')");
      await role();
      check(await count("select * from storage.objects where name='9001/orphan.jpg'") === 0);
      check(await count("select * from storage.objects where name in ('9001/foreign-owner.jpg','9001/committed.jpg','9001/bukti.jpg')") === 3);
      await role(ids.teacher);
      await db.exec("delete from storage.objects where name='9001/staff-committed.jpg'");
      await role();
      check(await count("select * from storage.objects where name='9001/staff-committed.jpg'") === 1);
    }));
    await t.step("private clocks, receipts, audits and internals cannot be invoked by clients", () => isolated(async () => {
      await role(ids.teacher);
      await rejected("select siab_private.write_now()", [], "42501");
      await rejected("select * from siab_private.operation_receipts", [], "42501");
      await rejected("select * from siab_private.school_write_audit", [], "42501");
      await rejected("select siab_private.letter_result(1)", [], "42501");
      await rejected("select public.siab_decide_letter(999999,'ditolak','uji',1,$1)", [key()], "42501");
    }));
    await t.step("deployment metadata scripts execute without modifying school records", async () => {
      const before = await count("select * from public.absensi");
      await db.exec(await file("../ops/02_stage3_preflight.sql"));
      await db.exec(await file("../ops/03_stage3_verify.sql"));
      check(await count("select * from public.absensi") === before);
    });
  } finally { await db.close(); }
});
