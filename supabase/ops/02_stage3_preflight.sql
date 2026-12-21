-- READ ONLY metadata and aggregate counts. Never outputs student rows or secrets.
-- Run after reviewing stage 2 and BEFORE applying the stage 3 migration.
select current_setting('server_version') postgres_version,
  to_regprocedure('public.siab_my_children()') is not null stage2_children_rpc,
  to_regprocedure('public.siab_my_push_identity()') is not null stage2_push_rpc;

select table_name,column_name,data_type,udt_name,column_default,is_identity,is_nullable
from information_schema.columns
where table_schema='public' and table_name in ('siswa','kelas','absensi','surat')
  and column_name in ('id','status','siswa_id','tanggal','tanggal_selesai','jenis',
    'keterangan','file_url','jam_masuk','jam_pulang','waktu_masuk','waktu_pulang',
    'created_at','updated_at','updated_by','reviewed_by','reviewed_at','version','source','surat_id')
order by table_name,ordinal_position;

-- Review supported active statuses without publishing individual identities.
select coalesce(to_jsonb(s)->>'status','<missing>') student_status,count(*) rows
from public.siswa s group by 1 order by 1;

-- A unique student/date key cannot be installed while historical duplicates exist.
-- Resolve them according to school records; do not delete rows merely to pass this check.
select count(*) duplicate_attendance_groups
from (select siswa_id,tanggal from public.absensi
  group by siswa_id,tanggal having count(*)>1) duplicates;

select count(*) null_attendance_student_or_date
from public.absensi where siswa_id is null or tanggal is null;

select coalesce(to_jsonb(s)->>'status','<missing>') letter_status,count(*) rows,
  count(*) filter(where nullif(to_jsonb(s)->>'reviewed_by','') is null
    or nullif(to_jsonb(s)->>'reviewed_at','') is null) missing_legacy_review_metadata
from public.surat s group by 1 order by 1;

select n.nspname schema_name,c.relname table_name,t.tgname trigger_name,
  pn.nspname function_schema,p.proname function_name,p.prosecdef security_definer
from pg_trigger t join pg_class c on c.oid=t.tgrelid
join pg_namespace n on n.oid=c.relnamespace
join pg_proc p on p.oid=t.tgfoid join pg_namespace pn on pn.oid=p.pronamespace
where n.nspname='public' and c.relname in ('siswa','absensi','surat') and not t.tgisinternal
order by c.relname,t.tgname;

select c.relname table_name,i.relname index_name,ix.indisunique,
  pg_get_indexdef(i.oid) index_definition
from pg_index ix join pg_class c on c.oid=ix.indrelid
join pg_namespace n on n.oid=c.relnamespace join pg_class i on i.oid=ix.indexrelid
where n.nspname='public' and c.relname in ('absensi','surat') order by c.relname,i.relname;
