-- Read-only checks for the database administrator. No private aliases or keys.
select status, count(*) as events, min(created_at) as oldest_event,
  min(next_attempt_at) as next_attempt
from siab_private.push_events
where created_at>now()-interval '1 day'
group by status order by status;

select last_error, count(*) as events, max(attempts) as max_attempts
from siab_private.push_events
where status in ('failed','partial','no_recipients') and created_at>now()-interval '1 day'
group by last_error order by events desc;

select count(*) as overdue_retryable_events from siab_private.push_events
where status in ('pending','failed') and next_attempt_at<now()-interval '5 minutes';

select count(*) as expired_leases from siab_private.push_events
where status='sending' and lease_until<now();

select p.proname,has_function_privilege('anon',p.oid,'EXECUTE') anon_execute,
  has_function_privilege('authenticated',p.oid,'EXECUTE') client_execute,
  has_function_privilege('service_role',p.oid,'EXECUTE') service_execute
from pg_proc p join pg_namespace n on n.oid=p.pronamespace
where n.nspname='public' and p.proname in ('siab_claim_push_batch','siab_claim_push_event',
  'siab_finish_push_attempt','siab_finish_push_event','siab_child_push_inbox');
