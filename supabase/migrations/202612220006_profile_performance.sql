-- Apply after 005. Count pending letters under the existing staff/RLS scope.
begin;
-- Clearing an optional contact/avatar must be representable as SQL NULL.
alter table public.guru alter column no_hp drop not null;
do $$
declare photo_column text;
begin
  if not exists(select 1 from information_schema.columns where table_schema='public'
      and table_name='guru' and column_name in ('foto_url','avatar_url')) then
    alter table public.guru add column avatar_url text;
  end if;
  for photo_column in select column_name from information_schema.columns
      where table_schema='public' and table_name='guru' and column_name in ('foto_url','avatar_url') loop
    execute format('alter table public.guru alter column %I drop not null',photo_column);
  end loop;
end $$;
create index if not exists siab_surat_student_date_idx on public.surat(siswa_id,tanggal desc,id desc);
create index if not exists siab_surat_status_date_idx on public.surat(status,tanggal desc,id desc);
create index if not exists siab_siswa_class_idx on public.siswa(kelas_id,id);

create or replace function public.siab_pending_surat_count(p_kelas_id bigint default null)
returns bigint language plpgsql stable security invoker set search_path='' as $$
declare total bigint;
begin
  if auth.uid() is null or not siab_private.is_staff() or
    (p_kelas_id is not null and not siab_private.can_teach_class(p_kelas_id)) then
    raise exception using errcode='42501',message='Class access denied';
  end if;
  select count(*) into total from public.surat l
    join public.siswa s on s.id=l.siswa_id
    where l.status='menunggu' and (p_kelas_id is null or s.kelas_id=p_kelas_id);
  return total;
end $$;
revoke all on function public.siab_pending_surat_count(bigint) from public,anon,authenticated;
grant execute on function public.siab_pending_surat_count(bigint) to authenticated;
notify pgrst,'reload schema';
commit;
