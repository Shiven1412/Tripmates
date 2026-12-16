-- Admin-only reads/moderation and atomic creator publication entitlements.
-- Apply after 20261027_prevent_client_privilege_escalation.sql and
-- 20261028_organizer_verification_workflows.sql.

drop policy if exists "Platform admins can read profiles" on public.profiles;
create policy "Platform admins can read profiles"
  on public.profiles for select to authenticated
  using (public.is_platform_admin());

drop policy if exists "Platform admins can read trips" on public.trips;
create policy "Platform admins can read trips"
  on public.trips for select to authenticated
  using (public.is_platform_admin());

create table if not exists public.admin_action_audit (
  id uuid primary key default gen_random_uuid(),
  actor_id uuid not null references public.profiles(id),
  action text not null check (action in ('TRIP_ARCHIVED')),
  target_type text not null check (target_type in ('TRIP')),
  target_id uuid not null,
  reason text not null check (char_length(trim(reason)) between 3 and 500),
  previous_value jsonb not null default '{}'::jsonb,
  new_value jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists admin_action_audit_created_at_idx
  on public.admin_action_audit(created_at desc);
alter table public.admin_action_audit enable row level security;
revoke all on public.admin_action_audit from public, anon, authenticated;
grant select on public.admin_action_audit to authenticated;
drop policy if exists "Platform admins can read admin action audit" on public.admin_action_audit;
create policy "Platform admins can read admin action audit"
  on public.admin_action_audit for select to authenticated
  using (public.is_platform_admin());

create or replace function public.moderate_trip(
  p_trip_id uuid,
  p_action text,
  p_reason text
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  previous_status text;
  normalized_reason text := nullif(trim(p_reason), '');
begin
  if not public.is_platform_admin() then
    raise exception 'Only platform administrators can moderate trips.' using errcode = '42501';
  end if;
  if p_action is distinct from 'ARCHIVE'
    or char_length(coalesce(normalized_reason, '')) not between 3 and 500 then
    raise exception 'A valid moderation action and reason are required.' using errcode = '22023';
  end if;

  select status into previous_status
  from public.trips
  where id = p_trip_id
  for update;
  if not found then
    raise exception 'Trip not found.' using errcode = 'P0002';
  end if;
  if previous_status = 'ARCHIVED' then
    raise exception 'This trip is already archived.' using errcode = 'P0002';
  end if;

  update public.trips
  set status = 'ARCHIVED', visibility = 'PRIVATE', updated_at = now()
  where id = p_trip_id;

  insert into public.admin_action_audit (
    actor_id, action, target_type, target_id, reason, previous_value, new_value
  ) values (
    auth.uid(), 'TRIP_ARCHIVED', 'TRIP', p_trip_id, normalized_reason,
    jsonb_build_object('status', previous_status),
    jsonb_build_object('status', 'ARCHIVED', 'visibility', 'PRIVATE')
  );
end;
$$;
revoke all on function public.moderate_trip(uuid, text, text) from public, anon;
grant execute on function public.moderate_trip(uuid, text, text) to authenticated;

create table if not exists public.creator_subscription_plans (
  id uuid primary key default gen_random_uuid(),
  plan_code text not null unique check (plan_code ~ '^[A-Z0-9_]{2,40}$'),
  name text not null check (char_length(trim(name)) between 2 and 100),
  price_amount numeric(12, 2) not null default 0 check (price_amount >= 0),
  currency text not null default 'INR' check (currency ~ '^[A-Z]{3}$'),
  duration_days integer not null default 0 check (duration_days >= 0),
  publication_limit integer check (publication_limit is null or publication_limit > 0),
  active boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.creator_subscription_plans enable row level security;
revoke all on public.creator_subscription_plans from public, anon, authenticated;
grant all on public.creator_subscription_plans to service_role;

insert into public.creator_subscription_plans (
  plan_code, name, price_amount, currency, duration_days, publication_limit, active
) values (
  'FREE', 'Free creator', 0, 'INR', 0, 1, true
)
on conflict (plan_code) do nothing;

create table if not exists public.creator_subscriptions (
  id uuid primary key default gen_random_uuid(),
  creator_id uuid not null references public.profiles(id) on delete cascade,
  plan_id uuid not null references public.creator_subscription_plans(id),
  status text not null check (status in ('PENDING','ACTIVE','PAST_DUE','CANCELLED','EXPIRED')),
  starts_at timestamptz not null,
  expires_at timestamptz not null,
  provider text,
  provider_subscription_id text unique,
  provider_payment_reference text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (expires_at > starts_at),
  check (provider is null or provider in ('RAZORPAY'))
);
create index if not exists creator_subscriptions_entitlement_idx
  on public.creator_subscriptions(creator_id, status, expires_at desc);
alter table public.creator_subscriptions enable row level security;
revoke all on public.creator_subscriptions from public, anon, authenticated;
grant all on public.creator_subscriptions to service_role;

create table if not exists public.creator_publication_ledger (
  id uuid primary key default gen_random_uuid(),
  creator_id uuid not null references public.profiles(id) on delete cascade,
  trip_id uuid not null,
  subscription_id uuid references public.creator_subscriptions(id),
  published_at timestamptz not null default now()
);
create index if not exists creator_publication_ledger_free_window_idx
  on public.creator_publication_ledger(creator_id, published_at desc)
  where subscription_id is null;
create index if not exists creator_publication_ledger_subscription_idx
  on public.creator_publication_ledger(subscription_id, published_at desc)
  where subscription_id is not null;
create index if not exists creator_publication_ledger_trip_idx
  on public.creator_publication_ledger(trip_id);
alter table public.creator_publication_ledger enable row level security;
revoke all on public.creator_publication_ledger from public, anon, authenticated;
grant all on public.creator_publication_ledger to service_role;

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
  if not will_be_public or was_public then
    return new;
  end if;

  perform 1 from public.profiles where id = new.created_by for update;
  if not found then
    raise exception 'Trip creator profile not found.' using errcode = '23503';
  end if;

  select s.id, s.starts_at, p.publication_limit
  into v_subscription_id, v_subscription_starts_at, v_publication_limit
  from public.creator_subscriptions s
  join public.creator_subscription_plans p on p.id = s.plan_id
  where s.creator_id = new.created_by
    and s.status = 'ACTIVE'
    and s.starts_at <= now()
    and s.expires_at > now()
    and p.active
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
revoke all on function public.enforce_creator_publication_entitlement() from public, anon, authenticated;

drop trigger if exists enforce_creator_publication_entitlement on public.trips;
create trigger enforce_creator_publication_entitlement
  after insert or update of status, visibility on public.trips
  for each row execute function public.enforce_creator_publication_entitlement();

create or replace function public.prevent_identity_self_approval()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  if new.status = 'APPROVED' and new.user_id = new.reviewed_by then
    raise exception 'Administrators cannot approve their own identity verification.' using errcode = '42501';
  end if;
  return new;
end;
$$;
drop trigger if exists a_prevent_identity_self_approval on public.identity_verifications;
create trigger a_prevent_identity_self_approval
  before insert or update of status, reviewed_by on public.identity_verifications
  for each row execute function public.prevent_identity_self_approval();

create or replace function public.prevent_organizer_self_approval()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  if new.status = 'APPROVED' and new.user_id = new.reviewed_by then
    raise exception 'Administrators cannot approve their own organizer application.' using errcode = '42501';
  end if;
  return new;
end;
$$;
drop trigger if exists prevent_organizer_self_approval on public.organizer_applications;
create trigger prevent_organizer_self_approval
  before insert or update of status, reviewed_by on public.organizer_applications
  for each row execute function public.prevent_organizer_self_approval();
