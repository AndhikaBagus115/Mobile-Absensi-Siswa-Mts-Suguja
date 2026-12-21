-- Apply after migrations 001 through 003. Store arrival separately from checkout.
begin;
alter table public.absensi
  add column if not exists is_late boolean,
  add column if not exists late_minutes integer,
  add column if not exists late_estimated boolean not null default false;

-- Existing records retain their recorded status. Historical checkout times can
-- only be compared with the current schedule; mark that inference as estimated.
-- Do not generate push notifications for a migration backfill.
alter table public.absensi disable trigger siab_queue_attendance_push;
update public.absensi a set
  is_late=case when a.status::text='terlambat' then true
    when a.status::text='hadir' then false
    when a.status::text='pulang' and a.waktu_masuk is not null and k.jam_masuk is not null
      then a.waktu_masuk>k.jam_masuk else null end,
  late_minutes=case when a.status::text in ('terlambat','pulang')
    and a.waktu_masuk is not null and k.jam_masuk is not null
    then greatest(0,floor(extract(epoch from (a.waktu_masuk-k.jam_masuk))/60)::integer) else null end,
  late_estimated=coalesce(a.status::text in ('terlambat','pulang') and a.waktu_masuk is not null and k.jam_masuk is not null,false)
from public.siswa s left join public.kelas k on k.id=s.kelas_id
where a.siswa_id=s.id and a.is_late is null;
alter table public.absensi enable trigger siab_queue_attendance_push;

create or replace function siab_private.capture_lateness()
returns trigger language plpgsql security definer set search_path='' as $$
declare target_time time;
begin
  if new.status::text not in ('hadir','terlambat','pulang') then
    new.is_late:=null; new.late_minutes:=null; new.late_estimated:=false;
    return new;
  end if;
  if tg_op='UPDATE' then
    if new.waktu_masuk is not distinct from old.waktu_masuk and
      (new.status::text=old.status::text or new.status::text='pulang') and
      old.status::text in ('hadir','terlambat','pulang') then
      new.is_late:=old.is_late; new.late_minutes:=old.late_minutes;
      new.late_estimated:=old.late_estimated;
      return new;
    end if;
  end if;
  new.is_late:=case when new.status::text='terlambat' then true
    when new.status::text='hadir' then false else null end;
  new.late_minutes:=null; new.late_estimated:=false;
  if new.waktu_masuk is not null then
    select k.jam_masuk into target_time from public.siswa s
      join public.kelas k on k.id=s.kelas_id where s.id=new.siswa_id;
    if target_time is not null then
      new.is_late:=new.waktu_masuk>target_time;
      new.late_minutes:=greatest(0,floor(extract(epoch from (new.waktu_masuk-target_time))/60)::integer);
    end if;
  end if;
  return new;
end $$;
revoke all on function siab_private.capture_lateness() from public,anon,authenticated;
drop trigger if exists siab_capture_lateness on public.absensi;
create trigger siab_capture_lateness before insert or update on public.absensi
  for each row execute function siab_private.capture_lateness();

-- Checkout remains a separate event. pulang_terlambat is the intersection
-- used to prevent double counting in older dashboard arithmetic.
create or replace function public.siab_guru_dashboard(p_guru_id uuid)
returns setof jsonb language sql stable security invoker set search_path='' as $$
  select jsonb_build_object('nama_kelas',k.nama_kelas,'total_siswa',count(s.id),
    'hadir',count(s.id) filter(where a.status::text='hadir' and not coalesce(a.is_late,false)),
    'terlambat',count(s.id) filter(where a.status::text in ('hadir','terlambat','pulang')
      and coalesce(a.is_late,a.status::text='terlambat')),
    'pulang',count(s.id) filter(where a.status::text='pulang'),
    'pulang_terlambat',count(s.id) filter(where a.status::text='pulang' and a.is_late),
    'sakit',count(s.id) filter(where a.status::text='sakit'),
    'izin',count(s.id) filter(where a.status::text='izin'),
    'alfa',count(s.id) filter(where a.status::text='alfa'))
  from public.kelas k left join public.siswa s on s.kelas_id=k.id and lower(btrim(s.status::text)) in ('aktif','active')
  left join public.absensi a on a.siswa_id=s.id and a.tanggal=(now() at time zone 'Asia/Jakarta')::date
  where p_guru_id=auth.uid() and siab_private.is_staff() and siab_private.can_teach_class(k.id)
  group by k.id,k.nama_kelas order by k.nama_kelas;
$$;

create or replace function public.siab_kelas_today(p_nama_kelas text)
returns setof jsonb language sql stable security invoker set search_path='' as $$
  select jsonb_build_object('id',s.id,'no',row_number() over(order by s.nama,s.id),
    'nama',s.nama,'status_absensi',a.status,'jam_masuk',a.waktu_masuk,'jam_pulang',a.waktu_pulang,
    'file_url',letter.file_url,'keterangan',to_jsonb(a)->>'keterangan',
    'is_late',a.is_late,'late_minutes',a.late_minutes,'late_estimated',a.late_estimated)
  from public.siswa s join public.kelas k on k.id=s.kelas_id
  left join public.absensi a on a.siswa_id=s.id and a.tanggal=(now() at time zone 'Asia/Jakarta')::date
  left join lateral(select su.file_url from public.surat su where su.siswa_id=s.id
    and su.tanggal::date=(now() at time zone 'Asia/Jakarta')::date and su.status::text='disetujui'
    and (su.id=a.surat_id or (a.source is null and a.surat_id is null))
    order by su.id desc limit 1) letter on true
  where k.nama_kelas=p_nama_kelas and lower(btrim(s.status::text)) in ('aktif','active')
    and siab_private.is_staff() and siab_private.can_teach_class(k.id) order by s.nama,s.id;
$$;
notify pgrst,'reload schema';
commit;
