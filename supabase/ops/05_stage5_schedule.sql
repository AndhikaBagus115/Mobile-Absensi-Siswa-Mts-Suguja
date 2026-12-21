-- Run as database admin only after migration 005, deployment of process-push,
-- and provisioning the dedicated Vault secrets described in the stage 5 guide.
-- This is an explicit deployment step, not part of migration 005.
do $$
declare project_url text; signing_secret text;
begin
  select decrypted_secret into strict project_url from vault.decrypted_secrets
    where name='siab_push_project_url';
  select decrypted_secret into strict signing_secret from vault.decrypted_secrets
    where name='siab_push_worker_secret';
  if project_url !~ '^https://[a-z0-9]+\.supabase\.co/?$' or length(signing_secret)<32 then
    raise exception 'Check worker project URL and signing secret';
  end if;
  perform cron.schedule('siab-process-push-stage5','* * * * *',$job$
    with credentials as (
      select (select decrypted_secret from vault.decrypted_secrets where name='siab_push_project_url') project_url,
        (select decrypted_secret from vault.decrypted_secrets where name='siab_push_worker_secret') signing_secret,
        floor(extract(epoch from clock_timestamp()))::bigint::text stamp
    )
    select net.http_post(
      url:=rtrim(project_url,'/')||'/functions/v1/process-push',
      headers:=jsonb_build_object('Content-Type','application/json','x-siab-timestamp',stamp,
        'x-siab-signature',encode(extensions.hmac('siab-push-worker:'||stamp,signing_secret,'sha256'),'hex')),
      body:='{}'::jsonb,timeout_milliseconds:=120000)
    from credentials
    where project_url ~ '^https://[a-z0-9]+\.supabase\.co/?$' and length(signing_secret)>=32;
  $job$);
end $$;
