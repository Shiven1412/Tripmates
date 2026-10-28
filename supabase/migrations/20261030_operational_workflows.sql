-- Authoritative operational records for admin finance, case management, and
-- advisory risk review. Apply after 20261029_admin_and_creator_entitlements.sql.

create table if not exists public.creator_payment_orders (
  id uuid primary key default gen_random_uuid(),
  creator_id uuid not null references public.profiles(id),
  plan_id uuid not null references public.creator_subscription_plans(id),
  amount_paise bigint not null check (amount_paise > 0),
  duration_days_snapshot integer not null check (duration_days_snapshot > 0),
  publication_limit_snapshot integer check (publication_limit_snapshot is null or publication_limit_snapshot > 0),
  currency text not null check (currency ~ '^[A-Z]{3}$'),
  status text not null check (status in ('CREATED','PAID','FAILED','PARTIALLY_REFUNDED','REFUNDED')),
  razorpay_order_id text unique,
  razorpay_payment_id text unique,
  razorpay_signature_verified boolean not null default false,
  paid_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.creator_payment_orders
  add column if not exists duration_days_snapshot integer not null default 30 check (duration_days_snapshot > 0),
  add column if not exists publication_limit_snapshot integer check (publication_limit_snapshot is null or publication_limit_snapshot > 0),
  add column if not exists idempotency_key uuid unique,
  add column if not exists subscription_id uuid references public.creator_subscriptions(id);
create index if not exists creator_payment_orders_creator_created_idx
  on public.creator_payment_orders(creator_id, created_at desc);
create index if not exists creator_payment_orders_status_created_idx
  on public.creator_payment_orders(status, created_at desc);
create unique index if not exists creator_payment_orders_one_pending_per_creator_idx
  on public.creator_payment_orders(creator_id)
  where status = 'CREATED';
alter table public.creator_payment_orders enable row level security;
revoke all on public.creator_payment_orders from public, anon, authenticated;
grant select on public.creator_payment_orders to authenticated;
drop policy if exists "Creators and admins can read payment orders" on public.creator_payment_orders;
create policy "Creators and admins can read payment orders"
  on public.creator_payment_orders for select to authenticated
  using (creator_id = auth.uid() or public.is_platform_admin());
grant all on public.creator_payment_orders to service_role;

create table if not exists public.razorpay_webhook_events (
  event_id text primary key,
  event_type text not null,
  received_at timestamptz not null default now(),
  processed_at timestamptz,
  processing_error text
);
alter table public.razorpay_webhook_events enable row level security;
revoke all on public.razorpay_webhook_events from public, anon, authenticated;
grant all on public.razorpay_webhook_events to service_role;

create table if not exists public.creator_refund_requests (
  id uuid primary key default gen_random_uuid(),
  payment_order_id uuid not null references public.creator_payment_orders(id),
  requested_by uuid not null references public.profiles(id),
  amount_paise bigint not null check (amount_paise > 0),
  reason text not null check (char_length(trim(reason)) between 3 and 500),
  status text not null check (status in ('REQUESTED','PROCESSING','SUCCEEDED','FAILED')),
  razorpay_refund_id text unique,
  failure_reason text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists creator_refund_requests_status_created_idx
  on public.creator_refund_requests(status, created_at desc);
alter table public.creator_refund_requests enable row level security;
revoke all on public.creator_refund_requests from public, anon, authenticated;
grant select on public.creator_refund_requests to authenticated;
drop policy if exists "Creators and admins can read refund requests" on public.creator_refund_requests;
create policy "Creators and admins can read refund requests"
  on public.creator_refund_requests for select to authenticated
  using (
    public.is_platform_admin()
    or exists (
      select 1 from public.creator_payment_orders payment
      where payment.id = payment_order_id and payment.creator_id = auth.uid()
    )
  );
grant all on public.creator_refund_requests to service_role;

alter table public.creator_subscription_plans enable row level security;
grant select on public.creator_subscription_plans to authenticated;
drop policy if exists "Users can read active creator plans" on public.creator_subscription_plans;
create policy "Users can read active creator plans"
  on public.creator_subscription_plans for select to authenticated
  using (active or public.is_platform_admin());
insert into public.creator_subscription_plans (
  plan_code, name, price_amount, currency, duration_days, publication_limit, active
) values (
  'CREATOR_MONTHLY', 'Creator Monthly', 0, 'INR', 30, 1, false
)
on conflict (plan_code) do nothing;

alter table public.creator_subscriptions enable row level security;
alter table public.creator_subscriptions
  add column if not exists publication_limit_snapshot integer
  check (publication_limit_snapshot is null or publication_limit_snapshot > 0);
alter table public.creator_subscriptions
  add column if not exists entitlement_snapshot boolean not null default false;
grant select on public.creator_subscriptions to authenticated;
drop policy if exists "Creators and admins can read subscriptions" on public.creator_subscriptions;
create policy "Creators and admins can read subscriptions"
  on public.creator_subscriptions for select to authenticated
  using (creator_id = auth.uid() or public.is_platform_admin());

create or replace function public.enforce_creator_publication_entitlement()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  was_public boolean := false;
  will_be_public boolean;
  v_subscription_id uuid;
  v_subscription_starts_at timestamptz;
  v_publication_limit integer;
  v_publication_count bigint;
begin
  if tg_op = 'UPDATE' then
    was_public := old.status in ('OPEN','FULL') and old.visibility = 'PUBLIC';
  end if;
  will_be_public := new.status in ('OPEN','FULL') and new.visibility = 'PUBLIC';
  if not will_be_public or was_public then return new; end if;

  perform 1 from public.profiles where id = new.created_by for update;
  if not found then
    raise exception 'Trip creator profile not found.' using errcode = '23503';
  end if;

  select s.id, s.starts_at,
         case when s.entitlement_snapshot then s.publication_limit_snapshot else p.publication_limit end
  into v_subscription_id, v_subscription_starts_at, v_publication_limit
  from public.creator_subscriptions s
  join public.creator_subscription_plans p on p.id = s.plan_id
  where s.creator_id = new.created_by
    and s.status = 'ACTIVE'
    and s.starts_at <= now()
    and s.expires_at > now()
  order by s.expires_at desc
  limit 1;

  if v_subscription_id is not null then
    if v_publication_limit is not null then
      select count(*) into v_publication_count
      from public.creator_publication_ledger ledger
      where ledger.subscription_id = v_subscription_id
        and ledger.published_at >= v_subscription_starts_at;
      if v_publication_count >= v_publication_limit then
        raise exception 'This creator subscription has reached its publication limit.' using errcode = 'P0001';
      end if;
    end if;
  else
    select count(*) into v_publication_count
    from public.creator_publication_ledger ledger
    where ledger.creator_id = new.created_by
      and ledger.subscription_id is null
      and ledger.published_at >= now() - interval '12 months';
    if v_publication_count >= 1 then
      raise exception 'Free creators may publish one trip in a rolling 12-month period. Drafts and edits do not use this allowance.' using errcode = 'P0001';
    end if;
  end if;

  insert into public.creator_publication_ledger (creator_id, trip_id, subscription_id)
  values (new.created_by, new.id, v_subscription_id);
  return new;
end;
$$;

create table if not exists public.support_cases (
  id uuid primary key default gen_random_uuid(),
  customer_id uuid not null references public.profiles(id),
  category text not null check (category in ('ACCOUNT','TRIP','PAYMENT','SAFETY','OTHER')),
  subject text not null check (char_length(trim(subject)) between 3 and 160),
  description text not null check (char_length(trim(description)) between 10 and 5000),
  status text not null default 'OPEN' check (status in ('OPEN','IN_PROGRESS','WAITING_FOR_CUSTOMER','RESOLVED','CLOSED')),
  priority text not null default 'NORMAL' check (priority in ('LOW','NORMAL','HIGH','URGENT')),
  assigned_to uuid references public.profiles(id),
  resolution text check (resolution is null or char_length(resolution) <= 2000),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  resolved_at timestamptz
);
create index if not exists support_cases_status_created_idx
  on public.support_cases(status, created_at asc);
create index if not exists support_cases_customer_created_idx
  on public.support_cases(customer_id, created_at desc);
alter table public.support_cases enable row level security;
revoke all on public.support_cases from public, anon, authenticated;
grant select on public.support_cases to authenticated;
drop policy if exists "Customers and admins can read support cases" on public.support_cases;
create policy "Customers and admins can read support cases"
  on public.support_cases for select to authenticated
  using (customer_id = auth.uid() or public.is_platform_admin());
grant all on public.support_cases to service_role;

create table if not exists public.support_case_events (
  id uuid primary key default gen_random_uuid(),
  case_id uuid not null references public.support_cases(id),
  actor_id uuid not null references public.profiles(id),
  event_type text not null check (event_type in ('CREATED','STATUS_CHANGED','PRIORITY_CHANGED','ASSIGNED','REPLY','INTERNAL_NOTE')),
  body text check (body is null or char_length(body) <= 5000),
  previous_value jsonb not null default '{}'::jsonb,
  new_value jsonb not null default '{}'::jsonb,
  visible_to_customer boolean not null default false,
  created_at timestamptz not null default now()
);
create index if not exists support_case_events_case_created_idx
  on public.support_case_events(case_id, created_at asc);
alter table public.support_case_events enable row level security;
revoke all on public.support_case_events from public, anon, authenticated;
grant select on public.support_case_events to authenticated;
drop policy if exists "Customers and admins can read support case events" on public.support_case_events;
create policy "Customers and admins can read support case events"
  on public.support_case_events for select to authenticated
  using (
    public.is_platform_admin()
    or (visible_to_customer and exists (
      select 1 from public.support_cases support_case
      where support_case.id = case_id and support_case.customer_id = auth.uid()
    ))
  );
grant all on public.support_case_events to service_role;

create table if not exists public.abuse_reports (
  id uuid primary key default gen_random_uuid(),
  reporter_id uuid not null references public.profiles(id),
  reported_user_id uuid references public.profiles(id),
  trip_id uuid references public.trips(id),
  category text not null check (category in ('HARASSMENT','SPAM','FRAUD','SAFETY','CONTENT','OTHER')),
  description text not null check (char_length(trim(description)) between 10 and 3000),
  status text not null default 'OPEN' check (status in ('OPEN','INVESTIGATING','ACTIONED','DISMISSED')),
  severity text not null default 'UNASSESSED' check (severity in ('UNASSESSED','LOW','MEDIUM','HIGH','URGENT')),
  assigned_to uuid references public.profiles(id),
  reviewer_note text check (reviewer_note is null or char_length(reviewer_note) <= 2000),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  reviewed_at timestamptz,
  reviewed_by uuid references public.profiles(id),
  check (reported_user_id is not null or trip_id is not null),
  check (reported_user_id is null or reported_user_id <> reporter_id)
);
create index if not exists abuse_reports_status_created_idx
  on public.abuse_reports(status, created_at asc);
create index if not exists abuse_reports_user_idx
  on public.abuse_reports(reported_user_id, created_at desc);
alter table public.abuse_reports enable row level security;
revoke all on public.abuse_reports from public, anon, authenticated;
grant select on public.abuse_reports to authenticated;
drop policy if exists "Reporters and admins can read abuse reports" on public.abuse_reports;
create policy "Reporters and admins can read abuse reports"
  on public.abuse_reports for select to authenticated
  using (reporter_id = auth.uid() or public.is_platform_admin());
grant all on public.abuse_reports to service_role;

create table if not exists public.platform_disputes (
  id uuid primary key default gen_random_uuid(),
  source text not null check (source in ('CREATOR_PAYMENT','TRIP_MEMBERSHIP','OTHER')),
  external_reference text,
  payment_order_id uuid references public.creator_payment_orders(id),
  opened_by uuid references public.profiles(id),
  counterparty_id uuid references public.profiles(id),
  amount_paise bigint check (amount_paise is null or amount_paise >= 0),
  currency text check (currency is null or currency ~ '^[A-Z]{3}$'),
  category text not null check (category in ('UNAUTHORIZED','DUPLICATE','NOT_RECEIVED','QUALITY','OTHER')),
  description text not null check (char_length(trim(description)) between 10 and 3000),
  status text not null default 'OPEN' check (status in ('OPEN','INVESTIGATING','WAITING_FOR_EVIDENCE','RESOLVED','CLOSED')),
  outcome text check (outcome is null or outcome in ('CUSTOMER_FAVOUR','MERCHANT_FAVOUR','PARTIAL','NO_ACTION')),
  resolution text check (resolution is null or char_length(resolution) <= 2000),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  resolved_at timestamptz,
  check (source <> 'CREATOR_PAYMENT' or payment_order_id is not null)
);
create index if not exists platform_disputes_status_created_idx
  on public.platform_disputes(status, created_at asc);
alter table public.platform_disputes enable row level security;
revoke all on public.platform_disputes from public, anon, authenticated;
grant select on public.platform_disputes to authenticated;
drop policy if exists "Dispute parties and admins can read disputes" on public.platform_disputes;
create policy "Dispute parties and admins can read disputes"
  on public.platform_disputes for select to authenticated
  using (opened_by = auth.uid() or counterparty_id = auth.uid() or public.is_platform_admin());
grant all on public.platform_disputes to service_role;

create table if not exists public.platform_risk_signals (
  id uuid primary key default gen_random_uuid(),
  source text not null check (source in ('FIRST_PARTY_EVENT','ABUSE_REPORT','PAYMENT_DISPUTE','ADMIN_NOTE')),
  subject_user_id uuid references public.profiles(id),
  related_report_id uuid references public.abuse_reports(id),
  related_dispute_id uuid references public.platform_disputes(id),
  signal_code text not null check (signal_code ~ '^[A-Z0-9_]{2,60}$'),
  severity text not null check (severity in ('LOW','MEDIUM','HIGH','URGENT')),
  summary text not null check (char_length(trim(summary)) between 3 and 500),
  status text not null default 'UNREVIEWED' check (status in ('UNREVIEWED','REVIEWED','DISMISSED')),
  first_seen_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now(),
  reviewed_by uuid references public.profiles(id),
  reviewed_at timestamptz,
  review_note text check (review_note is null or char_length(review_note) <= 1000),
  created_at timestamptz not null default now()
);
create index if not exists platform_risk_signals_severity_seen_idx
  on public.platform_risk_signals(status, severity, last_seen_at desc);
alter table public.platform_risk_signals enable row level security;
revoke all on public.platform_risk_signals from public, anon, authenticated;
grant select on public.platform_risk_signals to authenticated;
drop policy if exists "Admins can read advisory risk signals" on public.platform_risk_signals;
create policy "Admins can read advisory risk signals"
  on public.platform_risk_signals for select to authenticated
  using (public.is_platform_admin());
grant all on public.platform_risk_signals to service_role;

create or replace function public.record_abuse_report_risk_signal()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  insert into public.platform_risk_signals (
    source, subject_user_id, related_report_id, signal_code, severity, summary
  ) values (
    'ABUSE_REPORT', new.reported_user_id, new.id, 'REPORT_SUBMITTED', 'LOW',
    'A user-submitted report requires human triage.'
  );
  return new;
end;
$$;
revoke all on function public.record_abuse_report_risk_signal() from public, anon, authenticated;
drop trigger if exists record_abuse_report_risk_signal on public.abuse_reports;
create trigger record_abuse_report_risk_signal
  after insert on public.abuse_reports
  for each row execute function public.record_abuse_report_risk_signal();

create table if not exists public.admin_workflow_audit (
  id uuid primary key default gen_random_uuid(),
  actor_id uuid not null references public.profiles(id),
  workflow text not null check (workflow in ('SUPPORT','ABUSE','DISPUTE','RISK','FINANCE')),
  action text not null,
  target_id uuid not null,
  reason text not null check (char_length(trim(reason)) between 3 and 1000),
  previous_value jsonb not null default '{}'::jsonb,
  new_value jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists admin_workflow_audit_created_idx
  on public.admin_workflow_audit(created_at desc);
alter table public.admin_workflow_audit enable row level security;
revoke all on public.admin_workflow_audit from public, anon, authenticated;
grant select on public.admin_workflow_audit to authenticated;
drop policy if exists "Admins can read operational workflow audit" on public.admin_workflow_audit;
create policy "Admins can read operational workflow audit"
  on public.admin_workflow_audit for select to authenticated
  using (public.is_platform_admin());
grant all on public.admin_workflow_audit to service_role;

create or replace function public.submit_support_case(
  p_category text,
  p_subject text,
  p_description text
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_case_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Sign in to contact support.' using errcode = '42501';
  end if;
  if p_category not in ('ACCOUNT','TRIP','PAYMENT','SAFETY','OTHER')
    or char_length(trim(coalesce(p_subject, ''))) not between 3 and 160
    or char_length(trim(coalesce(p_description, ''))) not between 10 and 5000 then
    raise exception 'Support case details are invalid.' using errcode = '22023';
  end if;
  insert into public.support_cases (customer_id, category, subject, description)
  values (auth.uid(), p_category, trim(p_subject), trim(p_description))
  returning id into v_case_id;
  insert into public.support_case_events (case_id, actor_id, event_type, body, visible_to_customer)
  values (v_case_id, auth.uid(), 'CREATED', 'Support request submitted.', true);
  return v_case_id;
end;
$$;
revoke all on function public.submit_support_case(text, text, text) from public, anon;
grant execute on function public.submit_support_case(text, text, text) to authenticated;

create or replace function public.reply_to_support_case(
  p_case_id uuid,
  p_message text
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_case public.support_cases%rowtype;
begin
  if auth.uid() is null then
    raise exception 'Sign in to reply to a support case.' using errcode = '42501';
  end if;
  if char_length(trim(coalesce(p_message, ''))) not between 2 and 2000 then
    raise exception 'Support reply must contain 2 to 2000 characters.' using errcode = '22023';
  end if;
  select * into v_case from public.support_cases
  where id = p_case_id and customer_id = auth.uid()
  for update;
  if not found then raise exception 'Support case not found.' using errcode = 'P0002'; end if;
  if v_case.status = 'CLOSED' then
    raise exception 'Closed support cases cannot receive replies.' using errcode = '22023';
  end if;
  insert into public.support_case_events (
    case_id, actor_id, event_type, body, previous_value, new_value, visible_to_customer
  ) values (
    p_case_id, auth.uid(), 'REPLY', trim(p_message),
    jsonb_build_object('status', v_case.status),
    jsonb_build_object('status', case when v_case.status in ('RESOLVED','WAITING_FOR_CUSTOMER') then 'OPEN' else v_case.status end),
    true
  );
  update public.support_cases
  set status = case when status in ('RESOLVED','WAITING_FOR_CUSTOMER') then 'OPEN' else status end,
      resolved_at = case when status = 'RESOLVED' then null else resolved_at end,
      updated_at = now()
  where id = p_case_id;
end;
$$;
revoke all on function public.reply_to_support_case(uuid, text) from public, anon;
grant execute on function public.reply_to_support_case(uuid, text) to authenticated;

create or replace function public.submit_abuse_report(
  p_reported_user_id uuid,
  p_trip_id uuid,
  p_category text,
  p_description text
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_report_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Sign in to submit a report.' using errcode = '42501';
  end if;
  if (p_reported_user_id is null and p_trip_id is null)
    or p_reported_user_id = auth.uid()
    or p_category not in ('HARASSMENT','SPAM','FRAUD','SAFETY','CONTENT','OTHER')
    or char_length(trim(coalesce(p_description, ''))) not between 10 and 3000 then
    raise exception 'Abuse report details are invalid.' using errcode = '22023';
  end if;
  insert into public.abuse_reports (reporter_id, reported_user_id, trip_id, category, description)
  values (auth.uid(), p_reported_user_id, p_trip_id, p_category, trim(p_description))
  returning id into v_report_id;
  return v_report_id;
end;
$$;
revoke all on function public.submit_abuse_report(uuid, uuid, text, text) from public, anon;
grant execute on function public.submit_abuse_report(uuid, uuid, text, text) to authenticated;

create or replace function public.admin_update_support_case(
  p_case_id uuid,
  p_status text,
  p_priority text,
  p_assigned_to uuid,
  p_note text,
  p_reason text
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_case public.support_cases%rowtype;
  v_event_type text;
begin
  if not public.is_platform_admin() then
    raise exception 'Only platform administrators can update support cases.' using errcode = '42501';
  end if;
  if p_status not in ('OPEN','IN_PROGRESS','WAITING_FOR_CUSTOMER','RESOLVED','CLOSED')
    or p_priority not in ('LOW','NORMAL','HIGH','URGENT')
    or char_length(trim(coalesce(p_reason, ''))) not between 3 and 1000
    or (p_note is not null and char_length(p_note) > 5000) then
    raise exception 'Support update is invalid.' using errcode = '22023';
  end if;
  select * into v_case from public.support_cases where id = p_case_id for update;
  if not found then raise exception 'Support case not found.' using errcode = 'P0002'; end if;

  update public.support_cases
  set status = p_status,
      priority = p_priority,
      assigned_to = p_assigned_to,
      resolution = case when p_status in ('RESOLVED','CLOSED') then nullif(trim(p_note), '') else resolution end,
      resolved_at = case when p_status in ('RESOLVED','CLOSED') then coalesce(resolved_at, now()) else null end,
      updated_at = now()
  where id = p_case_id;

  v_event_type := case
    when p_status is distinct from v_case.status then 'STATUS_CHANGED'
    when p_priority is distinct from v_case.priority then 'PRIORITY_CHANGED'
    when p_assigned_to is distinct from v_case.assigned_to then 'ASSIGNED'
    else 'INTERNAL_NOTE'
  end;
  if p_note is not null and btrim(p_note) <> '' then
    insert into public.support_case_events (
      case_id, actor_id, event_type, body, previous_value, new_value, visible_to_customer
    ) values (
      p_case_id, auth.uid(), v_event_type, p_note,
      jsonb_build_object('status', v_case.status, 'priority', v_case.priority, 'assigned_to', v_case.assigned_to),
      jsonb_build_object('status', p_status, 'priority', p_priority, 'assigned_to', p_assigned_to),
      p_status = 'WAITING_FOR_CUSTOMER' or p_status in ('RESOLVED','CLOSED')
    );
  end if;
  insert into public.admin_workflow_audit (actor_id, workflow, action, target_id, reason, previous_value, new_value)
  values (auth.uid(), 'SUPPORT', 'CASE_UPDATED', p_case_id, trim(p_reason),
    jsonb_build_object('status', v_case.status, 'priority', v_case.priority, 'assigned_to', v_case.assigned_to),
    jsonb_build_object('status', p_status, 'priority', p_priority, 'assigned_to', p_assigned_to));
end;
$$;
revoke all on function public.admin_update_support_case(uuid, text, text, uuid, text, text) from public, anon;
grant execute on function public.admin_update_support_case(uuid, text, text, uuid, text, text) to authenticated;

create or replace function public.admin_review_abuse_report(
  p_report_id uuid,
  p_status text,
  p_severity text,
  p_reviewer_note text,
  p_reason text
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_report public.abuse_reports%rowtype;
begin
  if not public.is_platform_admin() then
    raise exception 'Only platform administrators can review abuse reports.' using errcode = '42501';
  end if;
  if p_status not in ('OPEN','INVESTIGATING','ACTIONED','DISMISSED')
    or p_severity not in ('UNASSESSED','LOW','MEDIUM','HIGH','URGENT')
    or char_length(trim(coalesce(p_reason, ''))) not between 3 and 1000
    or (p_reviewer_note is not null and char_length(p_reviewer_note) > 2000) then
    raise exception 'Abuse report review is invalid.' using errcode = '22023';
  end if;
  select * into v_report from public.abuse_reports where id = p_report_id for update;
  if not found then raise exception 'Abuse report not found.' using errcode = 'P0002'; end if;
  update public.abuse_reports
  set status = p_status, severity = p_severity, reviewer_note = nullif(trim(p_reviewer_note), ''),
      reviewed_at = now(), reviewed_by = auth.uid(), updated_at = now()
  where id = p_report_id;
  insert into public.admin_workflow_audit (actor_id, workflow, action, target_id, reason, previous_value, new_value)
  values (auth.uid(), 'ABUSE', 'REPORT_REVIEWED', p_report_id, trim(p_reason),
    jsonb_build_object('status', v_report.status, 'severity', v_report.severity),
    jsonb_build_object('status', p_status, 'severity', p_severity));
end;
$$;
revoke all on function public.admin_review_abuse_report(uuid, text, text, text, text) from public, anon;
grant execute on function public.admin_review_abuse_report(uuid, text, text, text, text) to authenticated;

create or replace function public.admin_update_dispute(
  p_dispute_id uuid,
  p_status text,
  p_outcome text,
  p_resolution text,
  p_reason text
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_dispute public.platform_disputes%rowtype;
begin
  if not public.is_platform_admin() then
    raise exception 'Only platform administrators can update disputes.' using errcode = '42501';
  end if;
  if p_status not in ('OPEN','INVESTIGATING','WAITING_FOR_EVIDENCE','RESOLVED','CLOSED')
    or (p_outcome is not null and p_outcome not in ('CUSTOMER_FAVOUR','MERCHANT_FAVOUR','PARTIAL','NO_ACTION'))
    or (p_resolution is not null and char_length(p_resolution) > 2000)
    or char_length(trim(coalesce(p_reason, ''))) not between 3 and 1000 then
    raise exception 'Dispute update is invalid.' using errcode = '22023';
  end if;
  select * into v_dispute from public.platform_disputes where id = p_dispute_id for update;
  if not found then raise exception 'Dispute not found.' using errcode = 'P0002'; end if;
  update public.platform_disputes
  set status = p_status, outcome = p_outcome, resolution = nullif(trim(p_resolution), ''),
      resolved_at = case when p_status in ('RESOLVED','CLOSED') then coalesce(resolved_at, now()) else null end,
      updated_at = now()
  where id = p_dispute_id;
  insert into public.admin_workflow_audit (actor_id, workflow, action, target_id, reason, previous_value, new_value)
  values (auth.uid(), 'DISPUTE', 'DISPUTE_UPDATED', p_dispute_id, trim(p_reason),
    jsonb_build_object('status', v_dispute.status, 'outcome', v_dispute.outcome),
    jsonb_build_object('status', p_status, 'outcome', p_outcome));
end;
$$;
revoke all on function public.admin_update_dispute(uuid, text, text, text, text) from public, anon;
grant execute on function public.admin_update_dispute(uuid, text, text, text, text) to authenticated;

create or replace function public.admin_create_dispute(
  p_source text,
  p_external_reference text,
  p_payment_order_id uuid,
  p_opened_by uuid,
  p_counterparty_id uuid,
  p_amount_paise bigint,
  p_currency text,
  p_category text,
  p_description text,
  p_reason text
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_dispute_id uuid;
begin
  if not public.is_platform_admin() then
    raise exception 'Only platform administrators can record disputes.' using errcode = '42501';
  end if;
  if p_source not in ('CREATOR_PAYMENT','TRIP_MEMBERSHIP','OTHER')
    or p_category not in ('UNAUTHORIZED','DUPLICATE','NOT_RECEIVED','QUALITY','OTHER')
    or char_length(trim(coalesce(p_description, ''))) not between 10 and 3000
    or char_length(trim(coalesce(p_reason, ''))) not between 3 and 1000
    or (p_amount_paise is not null and p_amount_paise < 0)
    or (p_currency is not null and p_currency !~ '^[A-Z]{3}$')
    or (p_source = 'CREATOR_PAYMENT' and p_payment_order_id is null) then
    raise exception 'Dispute details are invalid.' using errcode = '22023';
  end if;
  insert into public.platform_disputes (
    source, external_reference, payment_order_id, opened_by, counterparty_id,
    amount_paise, currency, category, description
  ) values (
    p_source, nullif(trim(p_external_reference), ''), p_payment_order_id, p_opened_by,
    p_counterparty_id, p_amount_paise, p_currency, p_category, trim(p_description)
  ) returning id into v_dispute_id;
  insert into public.platform_risk_signals (
    source, subject_user_id, related_dispute_id, signal_code, severity, summary
  ) values (
    'PAYMENT_DISPUTE', p_opened_by, v_dispute_id, 'DISPUTE_OPENED', 'MEDIUM',
    'A dispute was recorded and needs human review.'
  );
  insert into public.admin_workflow_audit (actor_id, workflow, action, target_id, reason, new_value)
  values (auth.uid(), 'DISPUTE', 'DISPUTE_RECORDED', v_dispute_id, trim(p_reason),
    jsonb_build_object('source', p_source, 'external_reference', p_external_reference));
  return v_dispute_id;
end;
$$;
revoke all on function public.admin_create_dispute(text, text, uuid, uuid, uuid, bigint, text, text, text, text) from public, anon;
grant execute on function public.admin_create_dispute(text, text, uuid, uuid, uuid, bigint, text, text, text, text) to authenticated;

create or replace function public.admin_review_risk_signal(
  p_signal_id uuid,
  p_status text,
  p_review_note text
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_signal public.platform_risk_signals%rowtype;
begin
  if not public.is_platform_admin() then
    raise exception 'Only platform administrators can review risk signals.' using errcode = '42501';
  end if;
  if p_status not in ('REVIEWED','DISMISSED')
    or char_length(trim(coalesce(p_review_note, ''))) not between 3 and 1000 then
    raise exception 'Risk review decision is invalid.' using errcode = '22023';
  end if;
  select * into v_signal from public.platform_risk_signals where id = p_signal_id for update;
  if not found then raise exception 'Risk signal not found.' using errcode = 'P0002'; end if;
  update public.platform_risk_signals
  set status = p_status, reviewed_by = auth.uid(), reviewed_at = now(), review_note = trim(p_review_note)
  where id = p_signal_id;
  insert into public.admin_workflow_audit (actor_id, workflow, action, target_id, reason, previous_value, new_value)
  values (auth.uid(), 'RISK', 'SIGNAL_REVIEWED', p_signal_id, trim(p_review_note),
    jsonb_build_object('status', v_signal.status),
    jsonb_build_object('status', p_status, 'automated_action', false));
end;
$$;
revoke all on function public.admin_review_risk_signal(uuid, text, text) from public, anon;
grant execute on function public.admin_review_risk_signal(uuid, text, text) to authenticated;

create or replace function public.admin_create_risk_signal(
  p_subject_user_id uuid,
  p_signal_code text,
  p_severity text,
  p_summary text,
  p_reason text
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_signal_id uuid;
begin
  if not public.is_platform_admin() then
    raise exception 'Only platform administrators can add risk signals.' using errcode = '42501';
  end if;
  if p_severity not in ('LOW','MEDIUM','HIGH','URGENT')
    or p_signal_code !~ '^[A-Z0-9_]{2,60}$'
    or char_length(trim(coalesce(p_summary, ''))) not between 3 and 500
    or char_length(trim(coalesce(p_reason, ''))) not between 3 and 1000 then
    raise exception 'Advisory signal details are invalid.' using errcode = '22023';
  end if;
  insert into public.platform_risk_signals (source, subject_user_id, signal_code, severity, summary)
  values ('ADMIN_NOTE', p_subject_user_id, p_signal_code, p_severity, trim(p_summary))
  returning id into v_signal_id;
  insert into public.admin_workflow_audit (actor_id, workflow, action, target_id, reason, new_value)
  values (auth.uid(), 'RISK', 'SIGNAL_CREATED', v_signal_id, trim(p_reason),
    jsonb_build_object('severity', p_severity, 'automated_action', false));
  return v_signal_id;
end;
$$;
revoke all on function public.admin_create_risk_signal(uuid, text, text, text, text) from public, anon;
grant execute on function public.admin_create_risk_signal(uuid, text, text, text, text) to authenticated;

create or replace function public.admin_request_creator_refund(
  p_payment_order_id uuid,
  p_amount_paise bigint,
  p_reason text
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_payment public.creator_payment_orders%rowtype;
  v_reserved_amount bigint;
  v_refund_id uuid;
begin
  if not public.is_platform_admin() then
    raise exception 'Only platform administrators can request creator refunds.' using errcode = '42501';
  end if;
  if p_amount_paise is null or p_amount_paise <= 0
    or char_length(trim(coalesce(p_reason, ''))) not between 3 and 500 then
    raise exception 'Refund amount and reason are required.' using errcode = '22023';
  end if;

  select * into v_payment
  from public.creator_payment_orders
  where id = p_payment_order_id
  for update;
  if not found or v_payment.status not in ('PAID','PARTIALLY_REFUNDED') or v_payment.razorpay_payment_id is null then
    raise exception 'Only captured creator payments can be refunded.' using errcode = 'P0002';
  end if;

  select coalesce(sum(amount_paise), 0) into v_reserved_amount
  from public.creator_refund_requests
  where payment_order_id = p_payment_order_id
    and status in ('REQUESTED','PROCESSING','SUCCEEDED');
  if v_reserved_amount + p_amount_paise > v_payment.amount_paise then
    raise exception 'Refund exceeds the remaining captured amount.' using errcode = '22023';
  end if;

  insert into public.creator_refund_requests (
    payment_order_id, requested_by, amount_paise, reason, status
  ) values (
    p_payment_order_id, auth.uid(), p_amount_paise, trim(p_reason), 'REQUESTED'
  ) returning id into v_refund_id;

  insert into public.admin_workflow_audit (actor_id, workflow, action, target_id, reason, new_value)
  values (auth.uid(), 'FINANCE', 'REFUND_REQUESTED', v_refund_id, trim(p_reason),
    jsonb_build_object('payment_order_id', p_payment_order_id, 'amount_paise', p_amount_paise));
  return v_refund_id;
end;
$$;
revoke all on function public.admin_request_creator_refund(uuid, bigint, text) from public, anon;
grant execute on function public.admin_request_creator_refund(uuid, bigint, text) to authenticated;

create or replace function public.complete_creator_payment(
  p_order_id text,
  p_payment_id text,
  p_amount_paise bigint,
  p_currency text
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_payment public.creator_payment_orders%rowtype;
  v_subscription_id uuid;
  v_subscription_start timestamptz;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Only the trusted payment service can record captured payments.' using errcode = '42501';
  end if;
  select * into v_payment
  from public.creator_payment_orders
  where razorpay_order_id = p_order_id
  for update;
  if not found then raise exception 'Payment order not found.' using errcode = 'P0002'; end if;
  if v_payment.status = 'PAID' and v_payment.razorpay_payment_id = p_payment_id then
    return v_payment.subscription_id;
  end if;
  if v_payment.status <> 'CREATED' or p_payment_id is null or btrim(p_payment_id) = '' then
    raise exception 'Payment order is not eligible for capture.' using errcode = '22023';
  end if;
  if p_amount_paise is distinct from v_payment.amount_paise
    or p_currency is distinct from v_payment.currency then
    raise exception 'Captured amount or currency does not match the stored order.' using errcode = '22023';
  end if;

  perform 1 from public.profiles where id = v_payment.creator_id for update;
  if not found then raise exception 'Creator profile not found.' using errcode = '23503'; end if;
  if v_payment.duration_days_snapshot <= 0 then
    raise exception 'The creator plan term stored with this order is invalid.' using errcode = '22023';
  end if;

  select greatest(now(), max(expires_at)) into v_subscription_start
  from public.creator_subscriptions
  where creator_id = v_payment.creator_id
    and status = 'ACTIVE'
    and expires_at > now();
  v_subscription_start := coalesce(v_subscription_start, now());

  insert into public.creator_subscriptions (
    creator_id, plan_id, status, starts_at, expires_at, provider, provider_subscription_id,
    provider_payment_reference, publication_limit_snapshot, entitlement_snapshot
  ) values (
    v_payment.creator_id, v_payment.plan_id, 'ACTIVE', v_subscription_start,
    v_subscription_start + make_interval(days => v_payment.duration_days_snapshot),
    'RAZORPAY', p_payment_id, p_payment_id, v_payment.publication_limit_snapshot, true
  ) returning id into v_subscription_id;

  update public.creator_payment_orders
  set status = 'PAID', razorpay_payment_id = p_payment_id,
      razorpay_signature_verified = true, paid_at = now(),
      subscription_id = v_subscription_id, updated_at = now()
  where id = v_payment.id;
  return v_subscription_id;
end;
$$;
revoke all on function public.complete_creator_payment(text, text, bigint, text) from public, anon, authenticated;
grant execute on function public.complete_creator_payment(text, text, bigint, text) to service_role;

create or replace function public.complete_creator_refund(
  p_refund_request_id uuid,
  p_provider_refund_id text,
  p_succeeded boolean,
  p_failure_reason text default null,
  p_amount_paise bigint default null
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_request public.creator_refund_requests%rowtype;
  v_payment_id uuid;
  v_refunded bigint;
  v_captured bigint;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Only the trusted payment service can reconcile refunds.' using errcode = '42501';
  end if;
  select * into v_request
  from public.creator_refund_requests
  where id = p_refund_request_id
  for update;
  if not found then raise exception 'Refund request not found.' using errcode = 'P0002'; end if;
  if v_request.status = 'SUCCEEDED' or (v_request.status = 'FAILED' and not p_succeeded) then return; end if;
  if v_request.status not in ('REQUESTED','PROCESSING') then
    raise exception 'Refund request is not eligible for reconciliation.' using errcode = '22023';
  end if;
  if p_succeeded and (p_provider_refund_id is null or btrim(p_provider_refund_id) = '') then
    raise exception 'Provider refund reference is required for a successful refund.' using errcode = '22023';
  end if;
  if p_succeeded and p_amount_paise is distinct from v_request.amount_paise then
    raise exception 'Provider refund amount does not match the authorized request.' using errcode = '22023';
  end if;

  update public.creator_refund_requests
  set status = case when p_succeeded then 'SUCCEEDED' else 'FAILED' end,
      razorpay_refund_id = case when p_succeeded then p_provider_refund_id else razorpay_refund_id end,
      failure_reason = case when p_succeeded then null else left(coalesce(p_failure_reason, 'Provider rejected refund.'), 1000) end,
      updated_at = now()
  where id = p_refund_request_id;

  select payment_order_id into v_payment_id
  from public.creator_refund_requests where id = p_refund_request_id;
  select amount_paise into v_captured
  from public.creator_payment_orders where id = v_payment_id for update;
  select coalesce(sum(amount_paise), 0) into v_refunded
  from public.creator_refund_requests
  where payment_order_id = v_payment_id and status = 'SUCCEEDED';
  update public.creator_payment_orders
  set status = case when v_refunded >= v_captured then 'REFUNDED'
                    when v_refunded > 0 then 'PARTIALLY_REFUNDED'
                    else status end,
      updated_at = now()
  where id = v_payment_id;
end;
$$;
revoke all on function public.complete_creator_refund(uuid, text, boolean, text, bigint) from public, anon, authenticated;
grant execute on function public.complete_creator_refund(uuid, text, boolean, text, bigint) to service_role;
