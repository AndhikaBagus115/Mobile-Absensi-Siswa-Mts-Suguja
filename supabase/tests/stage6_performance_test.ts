import { PGlite } from "@electric-sql/pglite";

const read = (name: string) => Deno.readTextFile(new URL(name, import.meta.url));
const teacherA = "11111111-1111-4111-8111-111111111111";
const teacherB = "22222222-2222-4222-8222-222222222222";
const admin = "33333333-3333-4333-8333-333333333333";
const parent = "44444444-4444-4444-8444-444444444444";
function check(condition: unknown, message: string): asserts condition {
  if (!condition) throw new Error(message);
}

Deno.test("stage 6 profile nulls and exact scoped letter count", async (t) => {
  const db = new PGlite();
  await db.waitReady;
  const role = async (name: string, actor?: string, method = "password") => {
    await db.exec(`reset role; set local role ${name}`);
    await db.query("select set_config('request.jwt.claims',$1,true)", [JSON.stringify({
      role: name, ...(actor ? { sub: actor, amr: [{ method }] } : {}),
    })]);
  };
  const value = async <T>(sql: string) => (await db.query<{result: T}>(`select ${sql} result`)).rows[0].result;
  const isolated = async (action: () => Promise<void>) => {
    await db.exec("begin");
    try { await action(); } finally { await db.exec("rollback"); }
  };
  const denied = async (sql: string) => {
    await db.exec("savepoint denied");
    let code = "";
    try { await db.exec(sql); } catch (error) { code=(error as {code?:string}).code ?? ""; }
    finally { await db.exec("rollback to savepoint denied; release savepoint denied"); }
    check(code === "42501", `Expected access denial, got ${code}`);
  };
  try {
    await db.exec(await read("./fixture.sql"));
    await db.exec("alter table public.guru add column foto_url text, add column avatar_url text; update public.guru set foto_url='synthetic-old',avatar_url='synthetic-old',no_hp='synthetic-phone'");
    await db.exec("alter table public.guru alter column foto_url set not null,alter column avatar_url set not null,alter column no_hp set not null");
    for (const migration of ["202611260001_access_and_private_storage.sql", "202611260002_authorized_push_events.sql"]) {
      await db.exec(await read(`../migrations/${migration}`));
    }
    await db.exec(await read("./stage3_fixture.sql"));
    for (const migration of ["202611270003_atomic_attendance_and_letters.sql", "202612210004_preserve_attendance_lateness.sql", "202612210005_push_delivery_worker.sql", "202612220006_profile_performance.sql"]) {
      await db.exec(await read(`../migrations/${migration}`));
    }
    // A realistic >1000 row history, including a second class and a closed letter.
    await db.exec(`insert into public.surat(siswa_id,tanggal,jenis,status,keterangan)
      select 9001,current_date-(n%90),'izin','menunggu','Synthetic' from generate_series(1,1248) n;
      insert into public.surat(siswa_id,tanggal,jenis,status,keterangan)
      select 9003,current_date-(n%90),'izin','menunggu','Synthetic' from generate_series(1,100) n;
      insert into public.surat(siswa_id,tanggal,jenis,status,keterangan) values(9001,current_date,'izin','ditolak','Synthetic');`);
    await t.step("exact scalar count exceeds the API row limit and respects class scope", () => isolated(async () => {
      await role("authenticated",teacherA);
      const count = await value<number>("public.siab_pending_surat_count()");
      check(count===1250, `Teacher A expected 1250, got ${count}`);
      check(await value<number>("public.siab_pending_surat_count(1)")===1250,"Class filter changed the count");
      await denied("select public.siab_pending_surat_count(2)");
      await role("authenticated",teacherB);
      check(await value<number>("public.siab_pending_surat_count()")===101,"Teacher B scope mismatch");
      await role("authenticated",admin);
      check(await value<number>("public.siab_pending_surat_count()")===1351,"Admin count mismatch");
      await role("authenticated",parent,"otp");
      await denied("select public.siab_pending_surat_count()");
      await role("anon");
      await denied("select public.siab_pending_surat_count()");
    }));
    await t.step("teacher can explicitly clear both avatar fields and phone within RLS", () => isolated(async () => {
      await role("authenticated",teacherA);
      const stored=await db.query<{no_hp:string|null;foto_url:string|null;avatar_url:string|null}>(
        `update public.guru set no_hp=null,foto_url=null,avatar_url=null where id='${teacherA}' returning no_hp,foto_url,avatar_url`);
      check(stored.rows.length===1 && Object.values(stored.rows[0]).every(v=>v===null),"Profile clear did not persist");
      const other=await db.query(`update public.guru set no_hp=null where id='${teacherB}' returning id`);
      check(other.rows.length===0,"Teacher edited another profile");
      await denied(`update public.guru set role='admin' where id='${teacherA}'`);
    }));
    await t.step("indexes support stable selective history queries", async () => {
      const count=await value<number>("(select count(*)::integer from pg_indexes where schemaname='public' and indexname in ('siab_surat_student_date_idx','siab_surat_status_date_idx','siab_siswa_class_idx'))");
      check(count===3,"Missing pagination indexes");
    });
  } finally { await db.close(); }
});
