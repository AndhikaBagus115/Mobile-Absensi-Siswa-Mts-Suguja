-- Stage 3. Apply after BOTH stage 2 migrations. Review ops/02_stage3_preflight.sql first.
-- No remote deployment is performed by adding this migration to the repository.
begin;

do $preflight$
declare column_info record; relation_name text; required_column text; parts text[];
begin
  if to_regclass('siab_private.push_events') is null then
    raise exception 'Apply both stage 2 migrations before stage 3';
  end if;
  if not exists(select 1 from information_schema.columns where table_schema='public'
      and table_name='siswa' and column_name='status') then
    raise exception 'Review siswa.status: stage 3 must not invent active status for existing students';
  end if;
  foreach required_column in array array['kelas.jam_masuk','kelas.jam_pulang','surat.status','surat.jenis'] loop
    parts:=string_to_array(required_column,'.');
    if not exists(select 1 from information_schema.columns where table_schema='public'
        and table_name=parts[1] and column_name=parts[2]) then
      raise exception 'Review required stage 3 column: public.%',required_column;
    end if;
  end loop;
  if exists(select 1 from information_schema.columns where table_schema='public'
      and table_name='kelas' and column_name in ('jam_masuk','jam_pulang')
      and data_type<>'time without time zone') then raise exception 'Class schedules must use TIME'; end if;
  if exists(select 1 from information_schema.columns where table_schema='public'
      and table_name='absensi' and column_name='source' and data_type<>'text') then
    raise exception 'Review public.absensi.source: expected TEXT';
  end if;
  if exists(select 1 from public.absensi group by siswa_id,tanggal having count(*)>1) then
    raise exception 'Resolve duplicate absensi student/date records before stage 3; no automatic deletion';
  end if;
  foreach relation_name in array array['absensi','surat'] loop
    if not exists(select 1 from information_schema.columns where table_schema='public'
        and table_name=relation_name and column_name='id'
        and (column_default is not null or is_identity='YES')) then
      raise exception 'public.%.id requires a reviewed sequence/default or identity',relation_name;
    end if;
    for column_info in select column_name,data_type from information_schema.columns
      where table_schema='public' and table_name=relation_name
        and column_name in ('created_at','updated_at','reviewed_at') loop
      if column_info.data_type<>'timestamp with time zone' then
        raise exception 'Review public.%.% timestamp type; historical timezone is not inferred',
          relation_name,column_info.column_name;
      end if;
    end loop;
  end loop;
  if exists(select 1 from information_schema.columns where table_schema='public'
      and table_name in ('absensi','surat') and column_name in ('tanggal','tanggal_selesai')
      and data_type<>'date') then raise exception 'Attendance/letter dates must use DATE'; end if;
  if exists(select 1 from information_schema.columns where table_schema='public'
      and table_name='absensi' and column_name in ('waktu_masuk','waktu_pulang')
      and data_type<>'time without time zone') then raise exception 'Attendance clock fields must use TIME'; end if;
  if exists(select 1 from information_schema.columns where table_schema='public'
      and table_name in ('absensi','surat') and column_name in ('updated_by','reviewed_by')
      and data_type<>'uuid') then raise exception 'Actor and reviewer columns must use UUID'; end if;
  if exists(select 1 from information_schema.columns where table_schema='public'
      and table_name='surat' and column_name='version' and data_type<>'bigint') then
    raise exception 'Review public.surat.version: expected BIGINT';
  end if;
  if exists(select 1 from information_schema.columns where table_schema='public'
      and table_name='surat' and column_name='version') then
    if exists(select 1 from public.surat where version is null or version<1) then
      raise exception 'Review null/nonpositive legacy surat versions before stage 3';
    end if;
  end if;
end $preflight$;

alter table public.absensi
  add column if not exists created_at timestamptz not null default now(),
  add column if not exists updated_at timestamptz,
  add column if not exists updated_by uuid references auth.users(id),
  add column if not exists source text,
  add column if not exists surat_id bigint references public.surat(id);
alter table public.surat
  add column if not exists tanggal_selesai date,
  add column if not exists keterangan text,
  add column if not exists reviewed_by uuid references auth.users(id),
  add column if not exists reviewed_at timestamptz,
  add column if not exists created_at timestamptz not null default now(),
  add column if not exists updated_at timestamptz,
  add column if not exists version bigint not null default 1;
alter table public.surat alter column version set default 1,alter column version set not null;
create unique index if not exists siab_absensi_student_date_unique on public.absensi(siswa_id,tanggal);

create table if not exists siab_private.operation_receipts (
  actor_id uuid not null references auth.users(id) on delete cascade,
  request_id uuid not null,
  operation text not null,
  fingerprint text not null,
  result jsonb not null,
  created_at timestamptz not null default now(),
  primary key(actor_id,request_id)
);
create table if not exists siab_private.school_write_audit (
  id bigint generated always as identity primary key,
  actor_id uuid not null references auth.users(id),
  operation text not null,
  record_id bigint not null,
  before_data jsonb,
  after_data jsonb not null,
  recorded_at timestamptz not null
);
alter table siab_private.operation_receipts enable row level security;
alter table siab_private.school_write_audit enable row level security;
revoke all on siab_private.operation_receipts,siab_private.school_write_audit from public,anon,authenticated;

-- This clock has no client grant or timestamp argument. Tests replace it only as DB owner.
create or replace function siab_private.write_now()
returns timestamptz language sql volatile set search_path='' as $$ select clock_timestamp(); $$;
create or replace function siab_private.utc_text(value timestamptz)
returns text language sql immutable set search_path='' as $$
  select to_char(value at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US"Z"');
$$;
create or replace function siab_private.lock_active_student(student_id bigint, allow_parent boolean default false)
returns void language plpgsql security definer set search_path='' as $$
declare student public.siswa%rowtype;
begin
  if auth.uid() is null then
    raise exception using errcode='42501',message='STUDENT_ACCESS_DENIED';
  end if;
  -- All four mutation paths lock the same student first, including multi-day approvals.
  select * into student from public.siswa where id=student_id for update;
  if student.id is null or not (
      (siab_private.is_staff() and siab_private.can_teach_class(student.kelas_id))
      or (allow_parent and siab_private.is_parent() and exists(
        select 1 from public.siab_wali_students ws where ws.wali_id=auth.uid() and ws.siswa_id=student.id))) then
    raise exception using errcode='42501',message='STUDENT_ACCESS_DENIED';
  end if;
  if not coalesce(lower(btrim(student.status::text)) in ('aktif','active'),false) then
    raise exception using errcode='P0001',message='STUDENT_INACTIVE';
  end if;
end $$;
create or replace function siab_private.replay_operation(request_id uuid,kind text,payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare receipt siab_private.operation_receipts%rowtype;
begin
  if request_id is null then raise exception using errcode='22023',message='REQUEST_ID_REQUIRED'; end if;
  select * into receipt from siab_private.operation_receipts r
    where r.actor_id=auth.uid() and r.request_id=replay_operation.request_id;
  if receipt.request_id is null then return null; end if;
  if receipt.operation<>kind or receipt.fingerprint<>siab_private.event_version(payload) then
    raise exception using errcode='P0001',message='REQUEST_CONFLICT';
  end if;
  return receipt.result || jsonb_build_object('duplicate',true);
end $$;
create or replace function siab_private.save_operation(request_id uuid,kind text,payload jsonb,result jsonb)
returns void language sql security definer set search_path='' as $$
  insert into siab_private.operation_receipts(actor_id,request_id,operation,fingerprint,result)
    values(auth.uid(),request_id,kind,siab_private.event_version(payload),result);
$$;
create or replace function siab_private.audit_write(kind text,record_id bigint,before_data jsonb,
  after_data jsonb,instant timestamptz)
returns void language sql security definer set search_path='' as $$
  insert into siab_private.school_write_audit(actor_id,operation,record_id,before_data,after_data,recorded_at)
    values(auth.uid(),kind,record_id,before_data,after_data,instant);
$$;
create or replace function siab_private.letter_result(letter_id bigint)
returns jsonb language sql stable security definer set search_path='' as $$
  select to_jsonb(l) || jsonb_build_object('nama_siswa',s.nama,'nis',s.nis,
    'kelas_id',s.kelas_id,'nama_kelas',k.nama_kelas)
  from public.surat l join public.siswa s on s.id=l.siswa_id
  left join public.kelas k on k.id=s.kelas_id where l.id=letter_id;
$$;
create or replace function siab_private.assert_document(student_id bigint,object_path text)
returns void language plpgsql security definer set search_path='' as $$
declare stored_owner text;
begin
  if object_path is null then return; end if;
  if siab_private.document_student(object_path) is distinct from student_id
      or object_path !~ '^[0-9]+/[A-Za-z0-9_.-]+\.(jpg|jpeg|png)$' then
    raise exception using errcode='22023',message='INVALID_DOCUMENT_PATH';
  end if;
  -- Match the cleanup lock: either attachment commits first, or deletion wins and this fails.
  select o.owner_id into stored_owner from storage.objects o
    where o.bucket_id='surat_keterangan' and o.name=object_path for update;
  if not found or not (stored_owner=auth.uid()::text or siab_private.is_staff()) then
    raise exception using errcode='42501',message='DOCUMENT_NOT_FOUND';
  end if;
end $$;

create or replace function siab_private.scan_attendance(p_siswa_id bigint,p_request_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare instant timestamptz; local_time timestamp; school_date date; schedule public.kelas%rowtype;
  attendance public.absensi%rowtype; before_row jsonb; payload jsonb; result jsonb;
  target_status public.absensi.status%type; check_in boolean; late_minutes integer:=0;
begin
  perform siab_private.lock_active_student(p_siswa_id);
  payload:=jsonb_build_object('siswa_id',p_siswa_id);
  result:=siab_private.replay_operation(p_request_id,'scan',payload);
  if result is not null then return result; end if;
  instant:=siab_private.write_now(); local_time:=instant at time zone 'Asia/Jakarta'; school_date:=local_time::date;
  select k.* into schedule from public.kelas k join public.siswa s on s.kelas_id=k.id where s.id=p_siswa_id;
  if schedule.id is null or schedule.jam_masuk is null or schedule.jam_pulang is null then
    raise exception using errcode='P0001',message='SCHEDULE_UNAVAILABLE';
  end if;
  select * into attendance from public.absensi where siswa_id=p_siswa_id and tanggal=school_date for update;
  before_row:=case when attendance.id is null then null else to_jsonb(attendance) end;
  if attendance.status::text in ('alfa','izin','sakit') then
    result:=jsonb_build_object('success',false,'message','STATUS_ABSENT','status',attendance.status,
      'is_check_in',false,'attendance_id',attendance.id);
  elsif attendance.waktu_pulang is not null then
    result:=jsonb_build_object('success',false,'message','ALREADY_CHECKED_OUT','status',attendance.status,
      'is_check_in',false,'attendance_id',attendance.id);
  elsif attendance.waktu_masuk is not null and local_time<(school_date+attendance.waktu_masuk)+interval '60 seconds' then
    result:=jsonb_build_object('success',false,'message','SCAN_TOO_SOON','status',attendance.status,
      'is_check_in',false,'attendance_id',attendance.id);
  elsif attendance.waktu_masuk is not null and local_time::time<schedule.jam_pulang then
    result:=jsonb_build_object('success',false,'message','BEFORE_CHECKOUT_TIME','status',attendance.status,
      'is_check_in',false,'attendance_id',attendance.id);
  else
    check_in:=attendance.waktu_masuk is null;
    if check_in then
      target_status:=case when local_time::time>schedule.jam_masuk then 'terlambat' else 'hadir' end;
      late_minutes:=greatest(0,floor(extract(epoch from local_time-(school_date+schedule.jam_masuk))/60)::integer);
      if attendance.id is null then
        insert into public.absensi(siswa_id,tanggal,status,waktu_masuk,created_at,updated_at,updated_by,source)
          values(p_siswa_id,school_date,target_status,local_time::time,instant,instant,auth.uid(),'scan')
          returning * into attendance;
      else
        update public.absensi set status=target_status,waktu_masuk=local_time::time,
          updated_at=instant,updated_by=auth.uid(),source='scan' where id=attendance.id returning * into attendance;
      end if;
    else
      update public.absensi set status='pulang',waktu_pulang=local_time::time,
        updated_at=instant,updated_by=auth.uid(),source='scan' where id=attendance.id returning * into attendance;
    end if;
    perform siab_private.audit_write('scan',attendance.id,before_row,to_jsonb(attendance),instant);
    result:=jsonb_build_object('success',true,'message',case when check_in then 'CHECKED_IN' else 'CHECKED_OUT' end,
      'status',attendance.status,'is_check_in',check_in,'late_minutes',late_minutes,'attendance_id',attendance.id);
  end if;
  -- Keep a stable machine reason, while the scanner receives readable feedback.
  result:=result||jsonb_build_object('reason',result->>'message','message',case result->>'message'
    when 'CHECKED_IN' then 'Presensi masuk berhasil dicatat.'
    when 'CHECKED_OUT' then 'Presensi pulang berhasil dicatat.'
    when 'STATUS_ABSENT' then 'Siswa tercatat '||coalesce(result->>'status','tidak hadir')||'. Perubahan memerlukan validasi guru.'
    when 'ALREADY_CHECKED_OUT' then 'Siswa sudah mencatat presensi pulang.'
    when 'SCAN_TOO_SOON' then 'Tunggu setidaknya 60 detik setelah presensi masuk.'
    when 'BEFORE_CHECKOUT_TIME' then 'Belum waktunya presensi pulang sesuai jadwal kelas.'
    else 'Presensi belum dapat diproses.' end);
  result:=result||jsonb_build_object('recorded_at',siab_private.utc_text(instant),'school_date',school_date,
    'school_time',local_time::time,'duplicate',false);
  perform siab_private.save_operation(p_request_id,'scan',payload,result);
  return result;
end $$;
create or replace function public.siab_scan_attendance(p_siswa_id bigint,p_request_id uuid)
returns jsonb language sql security invoker set search_path='' as $$
  select siab_private.scan_attendance(p_siswa_id,p_request_id);
$$;

create or replace function siab_private.record_attendance(p_siswa_id bigint,p_tanggal date,p_status text,
  p_keterangan text,p_file_path text,p_request_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare instant timestamptz; school_date date; attendance public.absensi%rowtype;
  before_row jsonb; payload jsonb; result jsonb; letter_id bigint; target_status public.absensi.status%type;
begin
  perform siab_private.lock_active_student(p_siswa_id);
  payload:=jsonb_build_object('siswa_id',p_siswa_id,'tanggal',p_tanggal,'status',p_status,
    'keterangan',p_keterangan,'file_path',p_file_path);
  result:=siab_private.replay_operation(p_request_id,'manual',payload);
  if result is not null then return result; end if;
  instant:=siab_private.write_now(); school_date:=(instant at time zone 'Asia/Jakarta')::date;
  if p_tanggal is null then raise exception using errcode='22023',message='INVALID_DATE_RANGE'; end if;
  if p_tanggal>school_date then raise exception using errcode='22023',message='DATE_OUT_OF_RANGE'; end if;
  if p_status is null
      or p_status not in ('hadir','terlambat','alfa','sakit','izin') or length(coalesce(p_keterangan,''))>2000 then
    raise exception using errcode='22023',message='INVALID_ATTENDANCE_INPUT';
  end if;
  if p_file_path is not null and p_status not in ('sakit','izin') then
    raise exception using errcode='22023',message='UNEXPECTED_DOCUMENT';
  end if;
  perform siab_private.assert_document(p_siswa_id,p_file_path);
  select * into attendance from public.absensi where siswa_id=p_siswa_id and tanggal=p_tanggal for update;
  before_row:=case when attendance.id is null then null else to_jsonb(attendance) end;
  if attendance.waktu_masuk is not null or attendance.waktu_pulang is not null
      or attendance.status::text='pulang' then
    raise exception using errcode='P0001',message='ATTENDANCE_CONFLICT';
  end if;
  if p_file_path is not null then
    insert into public.surat(siswa_id,tanggal,jenis,keterangan,file_url,status,catatan_guru,
      reviewed_by,reviewed_at,created_at,updated_at)
      values(p_siswa_id,p_tanggal,p_status,p_keterangan,p_file_path,'disetujui',p_keterangan,
        auth.uid(),instant,instant,instant) returning id into letter_id;
    perform siab_private.audit_write('manual_letter',letter_id,null,siab_private.letter_result(letter_id),instant);
  end if;
  target_status:=p_status;
  insert into public.absensi(siswa_id,tanggal,status,keterangan,source,surat_id,
    created_at,updated_at,updated_by)
    values(p_siswa_id,p_tanggal,target_status,nullif(btrim(p_keterangan),''),'manual',letter_id,instant,instant,auth.uid())
    on conflict(siswa_id,tanggal) do update set status=excluded.status,keterangan=excluded.keterangan,
      source=excluded.source,surat_id=excluded.surat_id,
      updated_at=excluded.updated_at,updated_by=excluded.updated_by
    returning * into attendance;
  perform siab_private.audit_write('manual',attendance.id,before_row,to_jsonb(attendance),instant);
  result:=to_jsonb(attendance)||jsonb_build_object('success',true,'attendance_id',attendance.id,
    'recorded_at',siab_private.utc_text(instant),'duplicate',false);
  perform siab_private.save_operation(p_request_id,'manual',payload,result);
  return result;
end $$;
create or replace function public.siab_record_attendance(p_siswa_id bigint,p_tanggal date,p_status text,
  p_keterangan text,p_file_path text,p_request_id uuid)
returns jsonb language sql security invoker set search_path='' as $$
  select siab_private.record_attendance(p_siswa_id,p_tanggal,p_status,p_keterangan,p_file_path,p_request_id);
$$;

create or replace function siab_private.submit_letter(p_siswa_id bigint,p_jenis text,p_tanggal_mulai date,
  p_tanggal_selesai date,p_keterangan text,p_file_path text,p_request_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare instant timestamptz; school_date date; end_date date; letter_id bigint; payload jsonb; result jsonb;
begin
  perform siab_private.lock_active_student(p_siswa_id,true);
  payload:=jsonb_build_object('siswa_id',p_siswa_id,'jenis',p_jenis,'tanggal_mulai',p_tanggal_mulai,
    'tanggal_selesai',p_tanggal_selesai,'keterangan',p_keterangan,'file_path',p_file_path);
  result:=siab_private.replay_operation(p_request_id,'submit_letter',payload);
  if result is not null then return result; end if;
  instant:=siab_private.write_now(); school_date:=(instant at time zone 'Asia/Jakarta')::date;
  end_date:=coalesce(p_tanggal_selesai,p_tanggal_mulai);
  if p_tanggal_mulai is null or end_date<p_tanggal_mulai or end_date-p_tanggal_mulai+1>31 then
    raise exception using errcode='22023',message='INVALID_DATE_RANGE';
  end if;
  if p_tanggal_mulai<school_date-7 or p_tanggal_mulai>school_date+30 or end_date>school_date+30 then
    raise exception using errcode='22023',message='DATE_OUT_OF_RANGE';
  end if;
  if p_jenis is null or p_jenis not in ('izin','sakit')
      or nullif(btrim(p_keterangan),'') is null or length(p_keterangan)>2000 then
    raise exception using errcode='22023',message='INVALID_LETTER_INPUT';
  end if;
  if p_jenis='sakit' and p_file_path is null then
    raise exception using errcode='22023',message='DOCUMENT_REQUIRED';
  end if;
  perform siab_private.assert_document(p_siswa_id,p_file_path);
  insert into public.surat(siswa_id,tanggal,tanggal_selesai,jenis,keterangan,file_url,status,created_at,updated_at)
    values(p_siswa_id,p_tanggal_mulai,p_tanggal_selesai,p_jenis,btrim(p_keterangan),p_file_path,'menunggu',instant,instant)
    returning id into letter_id;
  result:=siab_private.letter_result(letter_id);
  perform siab_private.audit_write('submit_letter',letter_id,null,result,instant);
  perform siab_private.save_operation(p_request_id,'submit_letter',payload,result);
  return result;
end $$;
create or replace function public.siab_submit_letter(p_siswa_id bigint,p_jenis text,p_tanggal_mulai date,
  p_tanggal_selesai date,p_keterangan text,p_file_path text,p_request_id uuid)
returns jsonb language sql security invoker set search_path='' as $$
  select siab_private.submit_letter(p_siswa_id,p_jenis,p_tanggal_mulai,p_tanggal_selesai,
    p_keterangan,p_file_path,p_request_id);
$$;

create or replace function siab_private.decide_letter(p_surat_id bigint,p_decision text,p_catatan text,
  p_expected_version bigint,p_request_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare student_id bigint; letter public.surat%rowtype; instant timestamptz; before_row jsonb;
  attendance public.absensi%rowtype; before_attendance jsonb; payload jsonb; result jsonb;
  day_value date; end_date date; attendance_status public.absensi.status%type;
  letter_status public.surat.status%type;
begin
  -- Read only the student key first; acquire all locks in student -> letter -> attendance order.
  select siswa_id into student_id from public.surat where id=p_surat_id;
  perform siab_private.lock_active_student(student_id);
  payload:=jsonb_build_object('surat_id',p_surat_id,'decision',p_decision,'catatan',p_catatan,
    'expected_version',p_expected_version);
  result:=siab_private.replay_operation(p_request_id,'decide_letter',payload);
  if result is not null then return result; end if;
  select * into letter from public.surat where id=p_surat_id for update;
  if letter.id is null or letter.siswa_id<>student_id or letter.status::text is distinct from 'menunggu' then
    raise exception using errcode='P0001',message='LETTER_ALREADY_DECIDED';
  end if;
  if p_expected_version is null or letter.version<>p_expected_version then
    raise exception using errcode='P0001',message='VERSION_CONFLICT';
  end if;
  if p_decision is null or p_decision not in ('disetujui','ditolak') or length(coalesce(p_catatan,''))>2000
      or (p_decision='ditolak' and nullif(btrim(p_catatan),'') is null) then
    raise exception using errcode='22023',message='INVALID_DECISION';
  end if;
  instant:=siab_private.write_now(); end_date:=coalesce(letter.tanggal_selesai,letter.tanggal);
  if letter.tanggal is null or end_date<letter.tanggal or end_date-letter.tanggal+1>31
      or letter.jenis::text not in ('izin','sakit') then
    raise exception using errcode='22023',message='INVALID_LEGACY_LETTER';
  end if;
  before_row:=to_jsonb(letter);
  if p_decision='disetujui' then
    attendance_status:=letter.jenis::text;
    for day_value in select generate_series(letter.tanggal,end_date,interval '1 day')::date loop
      if extract(isodow from day_value)=7 then continue; end if;
      select * into attendance from public.absensi where siswa_id=student_id and tanggal=day_value for update;
      before_attendance:=case when attendance.id is null then null else to_jsonb(attendance) end;
      if attendance.id is not null and (attendance.waktu_masuk is not null or attendance.waktu_pulang is not null
          or attendance.status::text in ('hadir','terlambat','pulang')
          or (attendance.status::text in ('izin','sakit') and attendance.surat_id is distinct from letter.id)) then
        raise exception using errcode='P0001',message='ATTENDANCE_CONFLICT';
      end if;
      insert into public.absensi(siswa_id,tanggal,status,keterangan,source,surat_id,created_at,updated_at,updated_by)
        values(student_id,day_value,attendance_status,letter.keterangan,'letter',letter.id,instant,instant,auth.uid())
        on conflict(siswa_id,tanggal) do update set status=excluded.status,keterangan=excluded.keterangan,
          source=excluded.source,surat_id=excluded.surat_id,updated_at=excluded.updated_at,updated_by=excluded.updated_by
        returning * into attendance;
      perform siab_private.audit_write('approve_letter_attendance',attendance.id,before_attendance,to_jsonb(attendance),instant);
    end loop;
  end if;
  -- Rejection changes only the request; it is not proof that a student is absent.
  letter_status:=p_decision;
  update public.surat set status=letter_status,catatan_guru=nullif(btrim(p_catatan),''),
    reviewed_by=auth.uid(),reviewed_at=instant,updated_at=instant,version=version+1
    where id=letter.id;
  result:=siab_private.letter_result(letter.id);
  perform siab_private.audit_write('decide_letter',letter.id,before_row,result,instant);
  perform siab_private.save_operation(p_request_id,'decide_letter',payload,result);
  return result;
end $$;
create or replace function public.siab_decide_letter(p_surat_id bigint,p_decision text,p_catatan text,
  p_expected_version bigint,p_request_id uuid)
returns jsonb language sql security invoker set search_path='' as $$
  select siab_private.decide_letter(p_surat_id,p_decision,p_catatan,p_expected_version,p_request_id);
$$;

-- Direct mutation privileges would bypass the transaction and its server clock.
revoke insert,update,delete on public.absensi,public.surat from public,anon,authenticated;

-- Safe Storage API cleanup after a known rollback. A committed reference always wins.
create or replace function siab_private.document_is_referenced(object_name text)
returns boolean language sql stable security definer set search_path='' as $$
  select exists(select 1 from public.surat s where s.file_url=object_name
    or split_part(s.file_url,'?',1) like '%/surat_keterangan/'||object_name)
    or exists(select 1 from public.absensi a where to_jsonb(a)->>'file_url'=object_name
      or split_part(to_jsonb(a)->>'file_url','?',1) like '%/surat_keterangan/'||object_name);
$$;
create or replace function siab_private.can_cleanup_document(object_name text,object_owner text)
returns boolean language plpgsql volatile security definer set search_path='' as $$
declare stored_owner text;
begin
  if auth.uid() is null or object_owner is distinct from auth.uid()::text
      or object_name !~ '^[0-9]+/[A-Za-z0-9_.-]+\.(jpg|jpeg|png)$' then return false; end if;
  -- VOLATILE is intentional: after a blocked row lock, the following query needs a fresh snapshot.
  select o.owner_id into stored_owner from storage.objects o
    where o.bucket_id='surat_keterangan' and o.name=object_name for update;
  if not found or stored_owner is distinct from auth.uid()::text then return false; end if;
  return siab_private.can_submit_letter(siab_private.document_student(object_name))
    and not siab_private.document_is_referenced(object_name);
end
$$;
drop policy if exists siab_document_guard_delete on storage.objects;
create policy siab_document_guard_delete on storage.objects as restrictive for delete to public using(
  (bucket_id<>'surat_keterangan' or siab_private.can_cleanup_document(name,owner_id))
  and (bucket_id<>'avatars' or (auth.uid() is not null and siab_private.is_staff()
    and (storage.foldername(name))[1]=auth.uid()::text)));
drop policy if exists siab_document_cleanup on storage.objects;
create policy siab_document_cleanup on storage.objects for delete to authenticated
  using(bucket_id='surat_keterangan' and siab_private.can_cleanup_document(name,owner_id));

-- Use one active-student scope for classroom list and dashboard. Historical rows remain readable.
create or replace function public.siab_guru_dashboard(p_guru_id uuid)
returns setof jsonb language sql stable security invoker set search_path='' as $$
  select jsonb_build_object('nama_kelas',k.nama_kelas,'total_siswa',count(s.id),
    'hadir',count(s.id) filter(where a.status::text='hadir'),
    'terlambat',count(s.id) filter(where a.status::text='terlambat'),
    'pulang',count(s.id) filter(where a.status::text='pulang'),
    'sakit',count(s.id) filter(where a.status::text='sakit'),
    'izin',count(s.id) filter(where a.status::text='izin'),
    'alfa',count(s.id) filter(where a.status::text='alfa'))
  from public.kelas k left join public.siswa s on s.kelas_id=k.id and lower(btrim(s.status::text)) in ('aktif','active')
  left join public.absensi a on a.siswa_id=s.id
    and a.tanggal::date=(now() at time zone 'Asia/Jakarta')::date
  where p_guru_id=auth.uid() and siab_private.is_staff()
    and siab_private.can_teach_class(k.id) group by k.id,k.nama_kelas order by k.nama_kelas;
$$;
create or replace function public.siab_kelas_today(p_nama_kelas text)
returns setof jsonb language sql stable security invoker set search_path='' as $$
  select jsonb_build_object('id',s.id,'no',row_number() over(order by s.nama,s.id),
    'nama',s.nama,'status_absensi',a.status,'jam_masuk',a.waktu_masuk,'jam_pulang',a.waktu_pulang,
    'file_url',letter.file_url,'keterangan',to_jsonb(a)->>'keterangan')
  from public.siswa s join public.kelas k on k.id=s.kelas_id
  left join public.absensi a on a.siswa_id=s.id
    and a.tanggal::date=(now() at time zone 'Asia/Jakarta')::date
  left join lateral(select su.file_url from public.surat su where su.siswa_id=s.id
    and su.tanggal::date=(now() at time zone 'Asia/Jakarta')::date and su.status::text='disetujui'
    and (su.id=a.surat_id or (a.source is null and a.surat_id is null))
    order by su.id desc limit 1) letter on true
  where k.nama_kelas=p_nama_kelas and lower(btrim(s.status::text)) in ('aktif','active') and siab_private.is_staff()
    and siab_private.can_teach_class(k.id) order by s.nama,s.id;
$$;

-- Alumni remain linked for historical reads; the status controls the new-request UI.
create or replace function siab_private.my_children()
returns setof jsonb language plpgsql stable security definer set search_path='' as $$
begin
  if not siab_private.is_parent() then
    raise exception using errcode='42501',message='Verified enrolled parent required';
  end if;
  return query select jsonb_build_object('id',s.id,'nis',s.nis,'nama',s.nama,
    'kelas_id',s.kelas_id,'nama_kelas',k.nama_kelas,'status',s.status,
    'wali_kelas_nama',contact.nama,'wali_kelas_no_hp',contact.no_hp)
    from public.siab_wali_students ws join public.siswa s on s.id=ws.siswa_id
    left join public.kelas k on k.id=s.kelas_id
    left join lateral(select g.nama,g.no_hp from public.guru g
      where g.id::text=coalesce(to_jsonb(k)->>'wali_kelas',to_jsonb(k)->>'wali_kelas_id')
        or (g.nama=to_jsonb(k)->>'wali_kelas' and siab_private.can_teach_class(k.id,g.id))
      order by g.id limit 1) contact on true
    where ws.wali_id=auth.uid() order by s.nama,s.id;
end $$;

revoke all on function siab_private.write_now(),siab_private.utc_text(timestamptz),
  siab_private.lock_active_student(bigint,boolean),siab_private.replay_operation(uuid,text,jsonb),
  siab_private.save_operation(uuid,text,jsonb,jsonb),siab_private.audit_write(text,bigint,jsonb,jsonb,timestamptz),
  siab_private.letter_result(bigint),siab_private.assert_document(bigint,text),
  siab_private.scan_attendance(bigint,uuid),siab_private.record_attendance(bigint,date,text,text,text,uuid),
  siab_private.submit_letter(bigint,text,date,date,text,text,uuid),
  siab_private.decide_letter(bigint,text,text,bigint,uuid),
  siab_private.document_is_referenced(text),siab_private.can_cleanup_document(text,text)
  from public,anon,authenticated;
revoke all on function public.siab_scan_attendance(bigint,uuid),
  public.siab_record_attendance(bigint,date,text,text,text,uuid),
  public.siab_submit_letter(bigint,text,date,date,text,text,uuid),
  public.siab_decide_letter(bigint,text,text,bigint,uuid) from public,anon,authenticated;
grant execute on function public.siab_scan_attendance(bigint,uuid),
  public.siab_record_attendance(bigint,date,text,text,text,uuid),
  public.siab_submit_letter(bigint,text,date,date,text,text,uuid),
  public.siab_decide_letter(bigint,text,text,bigint,uuid),
  siab_private.scan_attendance(bigint,uuid),siab_private.record_attendance(bigint,date,text,text,text,uuid),
  siab_private.submit_letter(bigint,text,date,date,text,text,uuid),
  siab_private.decide_letter(bigint,text,text,bigint,uuid),
  siab_private.can_cleanup_document(text,text) to authenticated;
notify pgrst,'reload schema';
commit;
