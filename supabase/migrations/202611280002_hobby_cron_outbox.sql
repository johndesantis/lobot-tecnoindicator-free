-- Daily Hobby cron can encounter never-attempted messages older than 23 hours.
-- Start the idempotency safety window on first claim, not event creation.
begin;

alter table public.price_alert_events add column email_first_attempt_at timestamptz;

-- Historical attempts have no recorded send timestamp. Use creation time
-- conservatively rather than risk retrying after the provider forgot the key.
update public.price_alert_events set email_first_attempt_at = created_at where email_attempts > 0;

create or replace function public.claim_price_alert_emails(p_limit integer default 20)
returns table(id uuid, email_to text, payload jsonb, lease_token uuid)
language plpgsql security definer set search_path = '' as $$
begin
  update public.price_alert_events e set email_status = 'expired'
    where e.email_status in ('pending','sending') and e.email_first_attempt_at < now() - interval '23 hours';
  update public.price_alert_events e set email_status = 'skipped'
    where e.email_status in ('pending','sending') and not exists (
      select 1 from public.price_alerts a join auth.users u on u.id = a.user_id
      where a.id = e.alert_id and a.enabled and a.email_enabled and a.revision = e.alert_revision
        and u.email_confirmed_at is not null and u.email = e.email_to
    );
  update public.price_alert_events e set email_status = 'failed'
    where e.email_status = 'sending' and e.lease_until < now() and e.email_attempts >= 5;
  return query
    with candidates as (
      select e.id from public.price_alert_events e where
        ((e.email_status = 'pending' and e.next_attempt_at <= now()) or
         (e.email_status = 'sending' and e.lease_until < now()))
        and e.email_attempts < 5
      order by e.created_at for update skip locked limit greatest(1,least(p_limit,50))
    )
    update public.price_alert_events e set email_status = 'sending', lease_token = gen_random_uuid(),
      lease_until = now() + interval '5 minutes', email_attempts = e.email_attempts + 1,
      email_first_attempt_at = coalesce(e.email_first_attempt_at, now())
    from candidates c where e.id = c.id
    returning e.id,e.email_to,e.payload,e.lease_token;
end;
$$;
revoke all on function public.claim_price_alert_emails(integer) from public, anon, authenticated;
grant execute on function public.claim_price_alert_emails(integer) to service_role;

create or replace function public.finish_price_alert_email(p_id uuid,p_lease uuid,p_sent boolean)
returns void language plpgsql security definer set search_path = '' as $$
begin
  update public.price_alert_events set
    email_status = case when p_sent is null then 'pending' when p_sent then 'sent' when email_attempts >= 5 then 'failed' else 'pending' end,
    email_attempts = case when p_sent is null then greatest(0,email_attempts - 1) else email_attempts end,
    email_first_attempt_at = case when p_sent is null and email_attempts <= 1 then null else email_first_attempt_at end,
    next_attempt_at = now() + interval '10 minutes', lease_until = null, lease_token = null
  where id = p_id and lease_token = p_lease and email_status = 'sending';
end;
$$;
revoke all on function public.finish_price_alert_email(uuid,uuid,boolean) from public, anon, authenticated;
grant execute on function public.finish_price_alert_email(uuid,uuid,boolean) to service_role;


commit;
