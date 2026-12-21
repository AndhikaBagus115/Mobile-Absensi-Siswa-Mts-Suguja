-- READ ONLY metadata checks after migrations 001, 002 and 003.
select c.relname table_name,
  has_table_privilege('anon',c.oid,'INSERT,UPDATE,DELETE') anon_direct_write,
  has_table_privilege('authenticated',c.oid,'INSERT,UPDATE,DELETE') authenticated_direct_write,
  has_any_column_privilege('authenticated',c.oid,'INSERT,UPDATE') authenticated_column_write
from pg_class c join pg_namespace n on n.oid=c.relnamespace
where n.nspname='public' and c.relname in ('absensi','surat'); -- all false

select p.oid::regprocedure function_signature,
  has_function_privilege('anon',p.oid,'EXECUTE') anon_execute,
  has_function_privilege('authenticated',p.oid,'EXECUTE') authenticated_execute
from pg_proc p join pg_namespace n on n.oid=p.pronamespace
where n.nspname='public' and p.proname in (
  'siab_scan_attendance','siab_record_attendance','siab_submit_letter','siab_decide_letter');
-- Four public RPCs: anon false, authenticated true. Actor checks remain inside.

select n.nspname schema_name,c.relname table_name,c.relrowsecurity,
  has_table_privilege('anon',c.oid,'SELECT,INSERT,UPDATE,DELETE') anon_access,
  has_table_privilege('authenticated',c.oid,'SELECT,INSERT,UPDATE,DELETE') authenticated_access
from pg_class c join pg_namespace n on n.oid=c.relnamespace
where n.nspname='siab_private' and c.relname in ('school_write_audit','operation_receipts');
-- RLS enabled; no direct client access.

select p.proname,
  has_function_privilege('anon',p.oid,'EXECUTE') anon_execute,
  has_function_privilege('authenticated',p.oid,'EXECUTE') authenticated_execute
from pg_proc p join pg_namespace n on n.oid=p.pronamespace
where n.nspname='siab_private' and p.proname='write_now'; -- both false

select i.relname index_name,ix.indisunique,pg_get_indexdef(i.oid) index_definition
from pg_index ix join pg_class c on c.oid=ix.indrelid
join pg_namespace n on n.oid=c.relnamespace join pg_class i on i.oid=ix.indexrelid
where n.nspname='public' and c.relname='absensi' and ix.indisunique;

select table_name,column_name,data_type,column_default,is_nullable
from information_schema.columns where table_schema='public'
  and ((table_name='surat' and column_name in ('version','reviewed_by','reviewed_at'))
    or (table_name='absensi' and column_name in ('updated_by','updated_at','created_at')))
order by table_name,column_name;
