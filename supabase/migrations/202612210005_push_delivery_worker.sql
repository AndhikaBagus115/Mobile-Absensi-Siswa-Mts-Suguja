-- Apply after 004. Store provider outcomes separately from business mutations.
begin;
alter table siab_private.push_events
  add column next_attempt_at timestamptz default now(),
  add column lease_token uuid,
  add column last_error text,
  add column target_accounts integer,
  add column provider_recipients integer,
  add column completed_at timestamptz;
alter table siab_private.push_events drop constraint push_events_status_check;
alter table siab_private.push_events add constraint push_events_status_check
  check(status in ('pending','sending','accepted','partial','no_recipients','failed','superseded','expired','sent'));
-- Prior versions called provider acceptance "sent". Preserve their history.
update siab_private.push_events set status='accepted',next_attempt_at=null,
  completed_at=created_at where status='sent';
update siab_private.push_events set status='expired',next_attempt_at=null,
  lease_token=null,lease_until=null,completed_at=now()
  where status in ('pending','failed','sending') and created_at<=now()-interval '1 day';
create index siab_push_events_due on siab_private.push_events(next_attempt_at,created_at)
  where status in ('pending','failed','sending');

-- Both the authenticated fast path and the scheduled worker use the same lease.
create or replace function siab_private.claim_push_job(p_event_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare job siab_private.push_events%rowtype; current_record jsonb;
  recipients jsonb; token uuid; instant timestamptz:=clock_timestamp();
begin
  select * into job from siab_private.push_events where id=p_event_id for update;
  if not found then return jsonb_build_object('status','no_event'); end if;
  if job.status in ('accepted','sent') then return jsonb_build_object('status','already_accepted'); end if;
  if job.status in ('partial','no_recipients','superseded','expired') then
    return jsonb_build_object('status',job.status);
  end if;
  if job.status='sending' and job.lease_until>instant then
    return jsonb_build_object('status','in_progress');
  end if;
  if job.created_at<=instant-interval '1 day' then
    update siab_private.push_events set status='expired',next_attempt_at=null,
      lease_token=null,lease_until=null,completed_at=instant where id=job.id;
    return jsonb_build_object('status','expired');
  end if;
  if job.status='failed' and job.next_attempt_at is null then
    return jsonb_build_object('status','failed');
  end if;
  if job.attempts>=6 then
    update siab_private.push_events set status='failed',next_attempt_at=null,
      lease_token=null,lease_until=null,last_error='attempt_limit',completed_at=instant where id=job.id;
    return jsonb_build_object('status','failed');
  end if;
  if job.next_attempt_at>instant then return jsonb_build_object('status','retry_scheduled'); end if;
  if job.event_type='attendance' then
    select to_jsonb(a) into current_record from public.absensi a where a.id=job.record_id;
  else
    select to_jsonb(s) into current_record from public.surat s where s.id=job.record_id;
  end if;
  if current_record is null or job.version<>siab_private.event_version(current_record) then
    update siab_private.push_events set status='superseded',next_attempt_at=null,
      lease_token=null,lease_until=null,completed_at=instant where id=job.id;
    return jsonb_build_object('status','superseded');
  end if;
  select jsonb_agg(distinct pi.external_id order by pi.external_id) into recipients
    from public.siab_wali_students ws join public.siab_wali_accounts w
      on w.user_id=ws.wali_id and w.active
    join siab_private.push_identities pi on pi.user_id=w.user_id
    where ws.siswa_id=job.siswa_id;
  if recipients is null then
    update siab_private.push_events set status='no_recipients',target_accounts=0,last_error='no_registered_identity',
      next_attempt_at=null,lease_token=null,lease_until=null,completed_at=instant
      where id=job.id;
    return jsonb_build_object('status','no_recipients');
  end if;
  if jsonb_array_length(recipients)>2000 then
    update siab_private.push_events set status='failed',last_error='audience_limit',
      next_attempt_at=null,lease_token=null,lease_until=null,completed_at=instant where id=job.id;
    return jsonb_build_object('status','failed');
  end if;
  token:=gen_random_uuid();
  update siab_private.push_events set status='sending',attempts=attempts+1,
    lease_token=token,lease_until=instant+interval '2 minutes',next_attempt_at=instant,
    target_accounts=jsonb_array_length(recipients) where id=job.id;
  return jsonb_build_object('status','ready','event_id',job.id,'lease_token',token,
    'event_type',job.event_type,'recipient_external_ids',recipients);
end $$;

create or replace function siab_private.claim_push_event(
  p_actor_id uuid,p_event_type text,p_record_id bigint)
returns jsonb language plpgsql security definer set search_path='' as $$
declare current_record jsonb; student bigint; event_id uuid;
  request_count integer; current_minute timestamptz;
begin
  if not siab_private.is_staff(p_actor_id) or p_event_type is null or
      p_event_type not in ('attendance','letter_decision') or p_record_id is null or p_record_id<=0 then
    raise exception using errcode='42501',message='Event access denied';
  end if;
  if p_event_type='attendance' then
    select to_jsonb(a) into current_record from public.absensi a where a.id=p_record_id;
  else
    select to_jsonb(s) into current_record from public.surat s where s.id=p_record_id;
  end if;
  student:=(current_record->>'siswa_id')::bigint;
  if current_record is null or student is null or not siab_private.can_write_student(student,p_actor_id) then
    raise exception using errcode='42501',message='Event access denied';
  end if;
  current_minute:=date_trunc('minute',clock_timestamp());
  insert into siab_private.push_rate_limits(actor_id,minute,requests)
    values(p_actor_id,current_minute,1) on conflict(actor_id,minute)
    do update set requests=siab_private.push_rate_limits.requests+1 returning requests into request_count;
  if request_count>120 then raise exception using errcode='P0001',message='RATE_LIMITED'; end if;
  delete from siab_private.push_rate_limits where minute<current_minute-interval '1 day';
  select e.id into event_id from siab_private.push_events e where e.event_type=p_event_type
    and e.record_id=p_record_id and e.version=siab_private.event_version(current_record)
    order by e.created_at desc limit 1;
  return siab_private.claim_push_job(event_id);
end $$;

create or replace function siab_private.claim_push_batch(p_limit integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare id_value uuid; job jsonb; jobs jsonb:='[]'::jsonb;
begin
  for id_value in select e.id from siab_private.push_events e
    where ((e.status in ('pending','failed') and e.next_attempt_at<=clock_timestamp())
      or (e.status='sending' and coalesce(e.lease_until,'-infinity'::timestamptz)<=clock_timestamp()))
    order by e.next_attempt_at nulls first,e.created_at
    limit greatest(1,least(coalesce(p_limit,30),50)) for update skip locked
  loop
    job:=siab_private.claim_push_job(id_value);
    if job->>'status'='ready' then jobs:=jobs||jsonb_build_array(job); end if;
  end loop;
  return jobs;
end $$;
create or replace function public.siab_claim_push_batch(p_limit integer default 50)
returns jsonb language sql security invoker set search_path='' as $$
  select siab_private.claim_push_batch(p_limit);
$$;

-- A late response from an expired lease cannot overwrite a newer attempt.
create or replace function siab_private.finish_push_attempt(p_event_id uuid,p_lease_token uuid,
  p_outcome text,p_provider_id uuid,p_provider_recipients integer,p_error_code text,p_retry_seconds integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare job siab_private.push_events%rowtype; instant timestamptz:=clock_timestamp();
  retry_at timestamptz; final_status text;
begin
  if p_outcome is null or p_outcome not in ('accepted','partial','no_recipients','retry','failed')
    or (p_outcome in ('accepted','partial') and p_provider_id is null)
    or (p_provider_recipients is not null and p_provider_recipients<0) then
    raise exception using errcode='22023',message='Invalid push outcome';
  end if;
  select * into job from siab_private.push_events where id=p_event_id and status='sending'
    and lease_token=p_lease_token for update;
  if not found then return jsonb_build_object('updated',false); end if;
  final_status:=case when p_outcome='retry' then 'failed' else p_outcome end;
  if p_outcome='retry' and job.attempts<6 then
    retry_at:=instant+make_interval(secs=>greatest(60*power(2,greatest(job.attempts-1,0))::integer,
      least(86400,greatest(coalesce(p_retry_seconds,0),0))));
    if retry_at>=job.created_at+interval '1 day' then retry_at:=null; end if;
  end if;
  update siab_private.push_events set status=final_status,provider_id=p_provider_id::text,
    provider_recipients=p_provider_recipients,last_error=left(p_error_code,64),
    next_attempt_at=retry_at,lease_token=null,lease_until=null,
    completed_at=case when retry_at is null then instant else null end where id=job.id;
  return jsonb_build_object('updated',true,'status',case when retry_at is not null
    then 'retry_scheduled' else final_status end);
end $$;
create or replace function public.siab_finish_push_attempt(p_event_id uuid,p_lease_token uuid,
  p_outcome text,p_provider_id uuid,p_provider_recipients integer,p_error_code text,p_retry_seconds integer)
returns jsonb language sql security invoker set search_path='' as $$
  select siab_private.finish_push_attempt(p_event_id,p_lease_token,p_outcome,p_provider_id,
    p_provider_recipients,p_error_code,p_retry_seconds);
$$;

-- Parents have an authoritative inbox even if push permission is disabled.
create or replace function siab_private.child_push_inbox(p_siswa_id bigint)
returns setof jsonb language plpgsql stable security definer set search_path='' as $$
begin
  if not siab_private.is_parent() or not exists(select 1 from public.siab_wali_students ws
    where ws.wali_id=auth.uid() and ws.siswa_id=p_siswa_id) then
    raise exception using errcode='42501',message='Student access denied';
  end if;
  return query select jsonb_build_object('event_id',e.id,'event_type',e.event_type,
    'siswa_id',e.siswa_id,'created_at',e.created_at)
  from siab_private.push_events e where e.siswa_id=p_siswa_id
    and e.created_at>now()-interval '30 days'
    order by e.created_at desc,e.id limit 50;
end $$;
create or replace function public.siab_child_push_inbox(p_siswa_id bigint)
returns setof jsonb language sql stable security invoker set search_path='' as $$
  select * from siab_private.child_push_inbox(p_siswa_id);
$$;

-- Retire the unfenced completion API. Service role is the only dispatch caller.
revoke all on function public.siab_finish_push_event(uuid,boolean,text),
  siab_private.finish_push_event(uuid,boolean,text) from public,anon,authenticated,service_role;
revoke all on function siab_private.claim_push_job(uuid),siab_private.claim_push_batch(integer),
  public.siab_claim_push_batch(integer),siab_private.finish_push_attempt(uuid,uuid,text,uuid,integer,text,integer),
  public.siab_finish_push_attempt(uuid,uuid,text,uuid,integer,text,integer),
  siab_private.child_push_inbox(bigint),public.siab_child_push_inbox(bigint) from public,anon,authenticated;
grant execute on function siab_private.claim_push_batch(integer),public.siab_claim_push_batch(integer),
  siab_private.finish_push_attempt(uuid,uuid,text,uuid,integer,text,integer),
  public.siab_finish_push_attempt(uuid,uuid,text,uuid,integer,text,integer) to service_role;
grant execute on function siab_private.child_push_inbox(bigint),public.siab_child_push_inbox(bigint) to authenticated;
notify pgrst,'reload schema';
commit;
