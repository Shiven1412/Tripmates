create table if not exists public.admin_finance_permissions (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  active boolean not null default true,
  granted_by uuid references public.profiles(id),
  reason text not null check (char_length(trim(reason)) between 3 and 500),
  updated_at timestamptz not null default now()
);
alter table public.admin_finance_permissions enable row level security;
revoke all on public.admin_finance_permissions from public, anon, authenticated;
grant select on public.admin_finance_permissions to authenticated;
drop policy if exists "Platform admins can read finance permissions" on public.admin_finance_permissions;
create policy "Platform admins can read finance permissions"
  on public.admin_finance_permissions for select to authenticated
  using (public.is_platform_admin());
grant all on public.admin_finance_permissions to service_role;

create or replace function public.is_finance_admin()
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select public.is_platform_admin()
    and exists (
      select 1
      from public.admin_finance_permissions permission
      where permission.user_id = auth.uid()
        and permission.active
    );
$$;
revoke all on function public.is_finance_admin() from public, anon;
grant execute on function public.is_finance_admin() to authenticated;

create table if not exists public.convenience_fee_configurations (
  id uuid primary key default gen_random_uuid(),
  percentage_basis_points integer not null check (percentage_basis_points between 0 and 10000),
  fixed_fee_paise bigint not null default 0 check (fixed_fee_paise >= 0),
  minimum_fee_paise bigint check (minimum_fee_paise is null or minimum_fee_paise >= 0),
  maximum_fee_paise bigint check (maximum_fee_paise is null or maximum_fee_paise >= 0),
  applicability text not null default 'TRIP_BUDGET' check (applicability = 'TRIP_BUDGET'),
  effective_at timestamptz not null,
  active boolean not null default true,
  created_by uuid not null references public.profiles(id),
  reason text not null check (char_length(trim(reason)) between 3 and 500),
  created_at timestamptz not null default now(),
  check (maximum_fee_paise is null or minimum_fee_paise is null or maximum_fee_paise >= minimum_fee_paise)
);
create index if not exists convenience_fee_effective_idx
  on public.convenience_fee_configurations (applicability, effective_at desc, created_at desc);
alter table public.convenience_fee_configurations enable row level security;
revoke all on public.convenience_fee_configurations from public, anon, authenticated;
grant select on public.convenience_fee_configurations to authenticated;
drop policy if exists "Platform admins can read convenience fee configuration" on public.convenience_fee_configurations;
create policy "Platform admins can read convenience fee configuration"
  on public.convenience_fee_configurations for select to authenticated
  using (public.is_platform_admin());
grant all on public.convenience_fee_configurations to service_role;

create table if not exists public.convenience_fee_audit_logs (
  id uuid primary key default gen_random_uuid(),
  configuration_id uuid not null references public.convenience_fee_configurations(id),
  actor_id uuid not null references public.profiles(id),
  previous_percentage_basis_points integer,
  new_percentage_basis_points integer not null,
  previous_fixed_fee_paise bigint,
  new_fixed_fee_paise bigint not null,
  previous_minimum_fee_paise bigint,
  new_minimum_fee_paise bigint,
  previous_maximum_fee_paise bigint,
  new_maximum_fee_paise bigint,
  previous_active boolean,
  new_active boolean not null,
  previous_effective_at timestamptz,
  new_effective_at timestamptz not null,
  reason text not null check (char_length(trim(reason)) between 3 and 500),
  created_at timestamptz not null default now()
);
create index if not exists convenience_fee_audit_created_idx
  on public.convenience_fee_audit_logs (created_at desc);
alter table public.convenience_fee_audit_logs enable row level security;
revoke all on public.convenience_fee_audit_logs from public, anon, authenticated;
grant select on public.convenience_fee_audit_logs to authenticated;
drop policy if exists "Platform admins can read convenience fee audit" on public.convenience_fee_audit_logs;
create policy "Platform admins can read convenience fee audit"
  on public.convenience_fee_audit_logs for select to authenticated
  using (public.is_platform_admin());
grant all on public.convenience_fee_audit_logs to service_role;

create or replace function public.admin_set_convenience_fee(
  p_percentage_basis_points integer,
  p_fixed_fee_paise bigint,
  p_minimum_fee_paise bigint,
  p_maximum_fee_paise bigint,
  p_active boolean,
  p_effective_at timestamptz,
  p_reason text,
  p_idempotency_key uuid
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_previous public.convenience_fee_configurations%rowtype;
  v_new_id uuid;
  v_reason text := nullif(trim(p_reason), '');
begin
  if not public.is_finance_admin() then
    raise exception 'An explicit finance administrator permission is required to change convenience fees.'
      using errcode = '42501';
  end if;
  if p_percentage_basis_points is null or p_percentage_basis_points not between 0 and 10000
    or p_fixed_fee_paise is null or p_fixed_fee_paise < 0
    or p_minimum_fee_paise < 0
    or p_maximum_fee_paise < 0
    or (p_maximum_fee_paise is not null and p_minimum_fee_paise is not null
      and p_maximum_fee_paise < p_minimum_fee_paise)
    or p_effective_at is null
    or p_effective_at < now() - interval '1 minute'
    or char_length(coalesce(v_reason, '')) not between 3 and 500
    or p_idempotency_key is null then
    raise exception 'Fee values, effective date, reason, and idempotency key must be valid.'
      using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('trip-budget-fees', 628341));

  select id into v_new_id
  from public.convenience_fee_configurations
  where id = p_idempotency_key;
  if found then
    return v_new_id;
  end if;

  select * into v_previous
  from public.convenience_fee_configurations
  where applicability = 'TRIP_BUDGET'
    and effective_at <= p_effective_at
  order by effective_at desc, created_at desc, id desc
  limit 1
  for update;

  insert into public.convenience_fee_configurations (
    id, percentage_basis_points, fixed_fee_paise, minimum_fee_paise,
    maximum_fee_paise, applicability, effective_at, active, created_by, reason
  ) values (
    p_idempotency_key, p_percentage_basis_points, p_fixed_fee_paise,
    p_minimum_fee_paise, p_maximum_fee_paise, 'TRIP_BUDGET',
    p_effective_at, p_active, auth.uid(), v_reason
  )
  returning id into v_new_id;

  insert into public.convenience_fee_audit_logs (
    configuration_id, actor_id,
    previous_percentage_basis_points, new_percentage_basis_points,
    previous_fixed_fee_paise, new_fixed_fee_paise,
    previous_minimum_fee_paise, new_minimum_fee_paise,
    previous_maximum_fee_paise, new_maximum_fee_paise,
    previous_active, new_active,
    previous_effective_at, new_effective_at, reason
  ) values (
    v_new_id, auth.uid(),
    v_previous.percentage_basis_points, p_percentage_basis_points,
    v_previous.fixed_fee_paise, p_fixed_fee_paise,
    v_previous.minimum_fee_paise, p_minimum_fee_paise,
    v_previous.maximum_fee_paise, p_maximum_fee_paise,
    v_previous.active, p_active,
    v_previous.effective_at, p_effective_at, v_reason
  );
  return v_new_id;
end;
$$;
revoke all on function public.admin_set_convenience_fee(integer, bigint, bigint, bigint, boolean, timestamptz, text, uuid) from public, anon;
grant execute on function public.admin_set_convenience_fee(integer, bigint, bigint, bigint, boolean, timestamptz, text, uuid) to authenticated;

create or replace function public.get_current_trip_budget_fee()
returns table (
  configuration_id uuid,
  active boolean,
  percentage_basis_points integer,
  fixed_fee_paise bigint,
  minimum_fee_paise bigint,
  maximum_fee_paise bigint,
  effective_at timestamptz
)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select configuration.id,
         coalesce(configuration.active, false),
         case when configuration.active then configuration.percentage_basis_points else 0 end,
         case when configuration.active then configuration.fixed_fee_paise else 0 end,
         case when configuration.active then configuration.minimum_fee_paise else null end,
         case when configuration.active then configuration.maximum_fee_paise else null end,
         configuration.effective_at
  from (select 1) seed
  left join lateral (
    select fee.*
    from public.convenience_fee_configurations fee
    where fee.applicability = 'TRIP_BUDGET'
      and fee.effective_at <= now()
    order by fee.effective_at desc, fee.created_at desc, fee.id desc
    limit 1
  ) configuration on true;
$$;
revoke all on function public.get_current_trip_budget_fee() from public, anon;
grant execute on function public.get_current_trip_budget_fee() to authenticated;

create table if not exists public.trip_budgets (
  id uuid primary key default gen_random_uuid(),
  trip_id uuid not null unique references public.trips(id) on delete cascade,
  created_by uuid not null references public.profiles(id),
  current_version_number integer,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (current_version_number is null or current_version_number > 0)
);

create table if not exists public.trip_budget_versions (
  id uuid primary key default gen_random_uuid(),
  budget_id uuid not null references public.trip_budgets(id) on delete cascade,
  trip_id uuid not null references public.trips(id) on delete cascade,
  version_number integer not null check (version_number > 0),
  base_total_paise bigint not null check (base_total_paise > 0),
  fee_configuration_id uuid references public.convenience_fee_configurations(id),
  fee_percentage_basis_points integer not null default 0 check (fee_percentage_basis_points between 0 and 10000),
  fixed_fee_paise_snapshot bigint not null default 0 check (fixed_fee_paise_snapshot >= 0),
  minimum_fee_paise_snapshot bigint check (minimum_fee_paise_snapshot is null or minimum_fee_paise_snapshot >= 0),
  maximum_fee_paise_snapshot bigint check (maximum_fee_paise_snapshot is null or maximum_fee_paise_snapshot >= 0),
  fee_amount_paise bigint not null default 0 check (fee_amount_paise >= 0),
  final_total_paise bigint not null check (final_total_paise >= base_total_paise),
  paying_member_count integer not null check (paying_member_count > 0),
  rounding_remainder_paise integer not null default 0 check (rounding_remainder_paise >= 0),
  published_by uuid not null references public.profiles(id),
  published_at timestamptz not null default now(),
  revision_reason text,
  idempotency_key uuid not null unique,
  unique (budget_id, version_number),
  check (version_number = 1 or char_length(trim(coalesce(revision_reason, ''))) between 3 and 500)
);
create index if not exists trip_budget_versions_trip_created_idx
  on public.trip_budget_versions (trip_id, version_number desc);

create table if not exists public.trip_budget_items (
  id uuid primary key default gen_random_uuid(),
  version_id uuid not null references public.trip_budget_versions(id) on delete cascade,
  expense_name text not null check (char_length(trim(expense_name)) between 1 and 120),
  description text check (description is null or char_length(description) <= 1000),
  category text check (category is null or char_length(category) <= 60),
  amount_paise bigint not null check (amount_paise > 0),
  sort_order integer not null check (sort_order > 0),
  created_at timestamptz not null default now(),
  unique (version_id, sort_order)
);
create index if not exists trip_budget_items_version_order_idx
  on public.trip_budget_items (version_id, sort_order);

create table if not exists public.trip_budget_allocations (
  id uuid primary key default gen_random_uuid(),
  version_id uuid not null references public.trip_budget_versions(id) on delete cascade,
  trip_id uuid not null references public.trips(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  amount_paise bigint not null check (amount_paise >= 0),
  previous_amount_paise bigint check (previous_amount_paise is null or previous_amount_paise >= 0),
  paid_amount_paise bigint not null default 0 check (paid_amount_paise >= 0),
  payment_reported_at timestamptz,
  payment_confirmed_at timestamptz,
  payment_confirmed_by uuid references public.profiles(id),
  provider_reference text,
  payment_status text not null default 'NOT_PAID' check (payment_status in (
    'NOT_PAID', 'PAYMENT_INITIATED', 'PAYMENT_PROCESSING', 'PAID',
    'PAYMENT_FAILED', 'REFUND_INITIATED', 'REFUNDED',
    'OUTSIDE_FELLO_REPORTED', 'OUTSIDE_FELLO_CONFIRMED'
  )),
  consent_required boolean not null default false,
  consented_at timestamptz,
  created_at timestamptz not null default now(),
  unique (version_id, user_id),
  check (paid_amount_paise <= amount_paise or payment_status in ('OUTSIDE_FELLO_CONFIRMED', 'PAID', 'REFUNDED'))
);
create index if not exists trip_budget_allocations_user_trip_idx
  on public.trip_budget_allocations (user_id, trip_id, version_id);

create table if not exists public.trip_budget_payment_events (
  id uuid primary key default gen_random_uuid(),
  allocation_id uuid not null references public.trip_budget_allocations(id) on delete cascade,
  trip_id uuid not null references public.trips(id) on delete cascade,
  user_id uuid not null references public.profiles(id),
  actor_id uuid not null references public.profiles(id),
  action text not null check (action in ('OUTSIDE_PAYMENT_REPORTED', 'OUTSIDE_PAYMENT_CONFIRMED')),
  amount_paise bigint not null check (amount_paise >= 0),
  created_at timestamptz not null default now()
);
create index if not exists trip_budget_payment_events_allocation_idx
  on public.trip_budget_payment_events (allocation_id, created_at desc);

alter table public.trip_budgets enable row level security;
alter table public.trip_budget_versions enable row level security;
alter table public.trip_budget_items enable row level security;
alter table public.trip_budget_allocations enable row level security;
alter table public.trip_budget_payment_events enable row level security;

revoke all on public.trip_budgets, public.trip_budget_versions,
  public.trip_budget_items, public.trip_budget_allocations
  from public, anon, authenticated;
grant select on public.trip_budgets, public.trip_budget_versions,
  public.trip_budget_items, public.trip_budget_allocations
  to authenticated;
revoke all on public.trip_budget_payment_events from public, anon, authenticated;
grant select on public.trip_budget_payment_events to authenticated;
grant all on public.trip_budgets, public.trip_budget_versions,
  public.trip_budget_items, public.trip_budget_allocations
  to service_role;
grant all on public.trip_budget_payment_events to service_role;

drop policy if exists "Trip participants can read budgets" on public.trip_budgets;
create policy "Trip participants can read budgets"
  on public.trip_budgets for select to authenticated
  using (
    public.is_platform_admin()
    or public.is_trip_owner(trip_id, auth.uid())
    or public.is_approved_trip_member(trip_id, auth.uid())
  );
drop policy if exists "Trip participants can read budget versions" on public.trip_budget_versions;
create policy "Trip participants can read budget versions"
  on public.trip_budget_versions for select to authenticated
  using (
    public.is_platform_admin()
    or public.is_trip_owner(trip_id, auth.uid())
    or public.is_approved_trip_member(trip_id, auth.uid())
  );
drop policy if exists "Trip participants can read budget items" on public.trip_budget_items;
create policy "Trip participants can read budget items"
  on public.trip_budget_items for select to authenticated
  using (
    exists (
      select 1 from public.trip_budget_versions version
      where version.id = trip_budget_items.version_id
        and (
          public.is_platform_admin()
          or public.is_trip_owner(version.trip_id, auth.uid())
          or public.is_approved_trip_member(version.trip_id, auth.uid())
        )
    )
  );
drop policy if exists "Users can read permitted budget allocations" on public.trip_budget_allocations;
create policy "Users can read permitted budget allocations"
  on public.trip_budget_allocations for select to authenticated
  using (
    user_id = auth.uid()
    or public.is_platform_admin()
    or public.is_trip_owner(trip_id, auth.uid())
  );
drop policy if exists "Trip participants and admins can read budget payment events" on public.trip_budget_payment_events;
create policy "Trip participants and admins can read budget payment events"
  on public.trip_budget_payment_events for select to authenticated
  using (
    user_id = auth.uid()
    or public.is_platform_admin()
    or public.is_trip_owner(trip_id, auth.uid())
  );

create or replace function public.publish_trip_budget(
  p_trip_id uuid,
  p_items jsonb,
  p_revision_reason text,
  p_idempotency_key uuid
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_trip public.trips%rowtype;
  v_budget_id uuid;
  v_version_id uuid;
  v_version_number integer;
  v_previous_version_id uuid;
  v_fee public.convenience_fee_configurations%rowtype;
  v_fee_configuration_id uuid;
  v_percent_bps integer := 0;
  v_fixed_fee_paise bigint := 0;
  v_minimum_fee_paise bigint;
  v_maximum_fee_paise bigint;
  v_base_total numeric := 0;
  v_fee_amount numeric := 0;
  v_final_total bigint;
  v_member_count integer;
  v_remainder integer;
  v_reason text := nullif(trim(p_revision_reason), '');
  v_item jsonb;
  v_name text;
  v_description text;
  v_category text;
  v_amount_paise bigint;
  v_sort_order integer := 0;
begin
  select * into v_trip
  from public.trips
  where id = p_trip_id
  for update;

  if not found then
    raise exception 'Trip not found.' using errcode = 'P0002';
  end if;
  if v_trip.created_by is distinct from auth.uid() then
    raise exception 'Only the trip organizer or agency can publish its budget.'
      using errcode = '42501';
  end if;
  if v_trip.status not in ('OPEN', 'FULL') then
    raise exception 'Only an open trip can have a published budget.'
      using errcode = '23514';
  end if;
  if p_idempotency_key is null
    or p_items is null
    or jsonb_typeof(p_items) is distinct from 'array' then
    raise exception 'A budget needs a valid idempotency key and between 1 and 50 items.'
      using errcode = '22023';
  end if;
  if jsonb_array_length(p_items) not between 1 and 50 then
    raise exception 'A budget needs a valid idempotency key and between 1 and 50 items.'
      using errcode = '22023';
  end if;

  insert into public.trip_budgets (trip_id, created_by)
  values (p_trip_id, auth.uid())
  on conflict (trip_id) do nothing;
  select id, current_version_number
  into v_budget_id, v_version_number
  from public.trip_budgets
  where trip_id = p_trip_id
  for update;

  select id into v_version_id
  from public.trip_budget_versions
  where idempotency_key = p_idempotency_key;
  if found then
    return v_version_id;
  end if;

  v_previous_version_id := (
    select id
    from public.trip_budget_versions
    where budget_id = v_budget_id
    order by version_number desc
    limit 1
  );
  v_version_number := coalesce(v_version_number, 0) + 1;
  if v_version_number > 1
    and char_length(coalesce(v_reason, '')) not between 3 and 500 then
    raise exception 'A revision reason of 3 to 500 characters is required.'
      using errcode = '22023';
  end if;

  for v_item in select value from jsonb_array_elements(p_items) as items(value)
  loop
    v_name := nullif(trim(v_item->>'expense_name'), '');
    v_description := nullif(trim(v_item->>'description'), '');
    v_category := nullif(trim(v_item->>'category'), '');
    if char_length(coalesce(v_name, '')) not between 1 and 120
      or char_length(coalesce(v_description, '')) > 1000
      or char_length(coalesce(v_category, '')) > 60
      or coalesce(v_item->>'amount_paise', '') !~ '^[0-9]{1,14}$' then
      raise exception 'Budget items need a name, a valid positive paise amount, and bounded text fields.'
        using errcode = '22023';
    end if;
    v_amount_paise := (v_item->>'amount_paise')::bigint;
    if v_amount_paise <= 0 then
      raise exception 'Each budget line item must be greater than zero.'
        using errcode = '22023';
    end if;
    v_sort_order := v_sort_order + 1;
    v_base_total := v_base_total + v_amount_paise;
    if v_base_total > 9000000000000000 then
      raise exception 'The budget total exceeds the supported maximum.'
        using errcode = '22003';
    end if;
  end loop;

  select count(*) into v_member_count
  from public.trip_members
  where trip_id = p_trip_id and status = 'APPROVED';
  if v_member_count < 1 then
    raise exception 'The trip must have at least one approved paying member.'
      using errcode = '23514';
  end if;

  select * into v_fee
  from public.convenience_fee_configurations configuration
  where configuration.applicability = 'TRIP_BUDGET'
    and configuration.effective_at <= now()
  order by configuration.effective_at desc, configuration.created_at desc, configuration.id desc
  limit 1;
  if found then
    v_fee_configuration_id := v_fee.id;
    if v_fee.active then
      v_percent_bps := v_fee.percentage_basis_points;
      v_fixed_fee_paise := v_fee.fixed_fee_paise;
      v_minimum_fee_paise := v_fee.minimum_fee_paise;
      v_maximum_fee_paise := v_fee.maximum_fee_paise;
      v_fee_amount := round(v_base_total * v_percent_bps / 10000) + v_fixed_fee_paise;
      if v_minimum_fee_paise is not null then
        v_fee_amount := greatest(v_fee_amount, v_minimum_fee_paise);
      end if;
      if v_maximum_fee_paise is not null then
        v_fee_amount := least(v_fee_amount, v_maximum_fee_paise);
      end if;
    end if;
  end if;

  if v_base_total + v_fee_amount > 9000000000000000 then
    raise exception 'The final budget total exceeds the supported maximum.'
      using errcode = '22003';
  end if;
  v_final_total := (v_base_total + v_fee_amount)::bigint;
  v_remainder := mod(v_final_total, v_member_count)::integer;

  insert into public.trip_budget_versions (
    budget_id, trip_id, version_number, base_total_paise,
    fee_configuration_id, fee_percentage_basis_points,
    fixed_fee_paise_snapshot, minimum_fee_paise_snapshot, maximum_fee_paise_snapshot,
    fee_amount_paise, final_total_paise, paying_member_count,
    rounding_remainder_paise, published_by, revision_reason, idempotency_key
  ) values (
    v_budget_id, p_trip_id, v_version_number, v_base_total::bigint,
    v_fee_configuration_id, v_percent_bps,
    v_fixed_fee_paise, v_minimum_fee_paise, v_maximum_fee_paise,
    v_fee_amount::bigint, v_final_total, v_member_count,
    v_remainder, auth.uid(), v_reason, p_idempotency_key
  )
  returning id into v_version_id;

  v_sort_order := 0;
  for v_item in select value from jsonb_array_elements(p_items) as items(value)
  loop
    v_sort_order := v_sort_order + 1;
    insert into public.trip_budget_items (
      version_id, expense_name, description, category, amount_paise, sort_order
    ) values (
      v_version_id,
      trim(v_item->>'expense_name'),
      nullif(trim(v_item->>'description'), ''),
      nullif(trim(v_item->>'category'), ''),
      (v_item->>'amount_paise')::bigint,
      v_sort_order
    );
  end loop;

  insert into public.trip_budget_allocations (
    version_id, trip_id, user_id, amount_paise, previous_amount_paise, paid_amount_paise,
    payment_reported_at, payment_confirmed_at, payment_confirmed_by,
    provider_reference, payment_status, consent_required
  )
  select v_version_id,
         p_trip_id,
         membership.user_id,
         (v_final_total / v_member_count)
           + case when ranked.member_number <= v_remainder then 1 else 0 end,
         previous_allocation.amount_paise,
         coalesce(previous_allocation.paid_amount_paise, 0),
         previous_allocation.payment_reported_at,
         previous_allocation.payment_confirmed_at,
         previous_allocation.payment_confirmed_by,
         previous_allocation.provider_reference,
         case
           when previous_allocation.payment_status in ('OUTSIDE_FELLO_CONFIRMED', 'PAID', 'REFUNDED')
             then previous_allocation.payment_status
           else 'NOT_PAID'
         end,
         v_previous_version_id is not null
           and (
             previous_allocation.id is null
             or ((v_final_total / v_member_count)
               + case when ranked.member_number <= v_remainder then 1 else 0 end)
                 > previous_allocation.amount_paise
           )
  from (
    select approved.user_id,
           row_number() over (order by approved.created_at, approved.user_id) as member_number
    from public.trip_members approved
    where approved.trip_id = p_trip_id
      and approved.status = 'APPROVED'
  ) ranked
  join public.trip_members membership
    on membership.trip_id = p_trip_id
   and membership.user_id = ranked.user_id
   and membership.status = 'APPROVED'
  left join public.trip_budget_allocations previous_allocation
    on previous_allocation.version_id = v_previous_version_id
   and previous_allocation.user_id = membership.user_id;

  update public.trip_budgets
  set current_version_number = v_version_number, updated_at = now()
  where id = v_budget_id;

  insert into public.trip_messages (trip_id, sender_id, body)
  values (
    p_trip_id,
    auth.uid(),
    'The organizer has published the official trip budget. View the breakdown in the Budget tab.'
  );

  return v_version_id;
end;
$$;
revoke all on function public.publish_trip_budget(uuid, jsonb, text, uuid) from public, anon;
grant execute on function public.publish_trip_budget(uuid, jsonb, text, uuid) to authenticated;

create or replace function public.accept_trip_budget_revision(p_version_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  update public.trip_budget_allocations allocation
  set consented_at = now()
  from public.trip_budget_versions version
  where allocation.version_id = version.id
    and allocation.version_id = p_version_id
    and allocation.user_id = auth.uid()
    and allocation.consent_required
    and version.trip_id = allocation.trip_id
    and exists (
      select 1 from public.trip_budgets budget
      where budget.id = version.budget_id
        and budget.current_version_number = version.version_number
    );

  if not found then
    raise exception 'No current budget revision requires your consent.'
      using errcode = 'P0002';
  end if;
end;
$$;
revoke all on function public.accept_trip_budget_revision(uuid) from public, anon;
grant execute on function public.accept_trip_budget_revision(uuid) to authenticated;

create or replace function public.report_trip_budget_external_payment(p_allocation_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_allocation public.trip_budget_allocations%rowtype;
begin
  select * into v_allocation
  from public.trip_budget_allocations
  where id = p_allocation_id
  for update;

  if not found or v_allocation.user_id is distinct from auth.uid() then
    raise exception 'Budget allocation not found for this account.'
      using errcode = '42501';
  end if;
  if v_allocation.consent_required and v_allocation.consented_at is null then
    raise exception 'Accept the increased budget amount before reporting payment.'
      using errcode = '23514';
  end if;
  if v_allocation.payment_status not in ('NOT_PAID', 'PAYMENT_FAILED') then
    raise exception 'This allocation cannot accept another outside-payment report.'
      using errcode = '23514';
  end if;

  update public.trip_budget_allocations
  set payment_status = 'OUTSIDE_FELLO_REPORTED',
      payment_reported_at = now()
  where id = p_allocation_id;

  insert into public.trip_budget_payment_events (
    allocation_id, trip_id, user_id, actor_id, action, amount_paise
  ) values (
    v_allocation.id, v_allocation.trip_id, v_allocation.user_id, auth.uid(),
    'OUTSIDE_PAYMENT_REPORTED', v_allocation.amount_paise
  );
end;
$$;
revoke all on function public.report_trip_budget_external_payment(uuid) from public, anon;
grant execute on function public.report_trip_budget_external_payment(uuid) to authenticated;

create or replace function public.confirm_trip_budget_external_payment(p_allocation_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_allocation public.trip_budget_allocations%rowtype;
begin
  select * into v_allocation
  from public.trip_budget_allocations
  where id = p_allocation_id
  for update;

  if not found
    or not public.is_trip_owner(v_allocation.trip_id, auth.uid()) then
    raise exception 'Only this trip organizer can confirm the outside-payment declaration.'
      using errcode = '42501';
  end if;
  if v_allocation.payment_status <> 'OUTSIDE_FELLO_REPORTED' then
    raise exception 'This allocation has no outside-payment declaration awaiting confirmation.'
      using errcode = '23514';
  end if;

  update public.trip_budget_allocations
  set payment_status = 'OUTSIDE_FELLO_CONFIRMED',
      paid_amount_paise = amount_paise,
      payment_confirmed_at = now(),
      payment_confirmed_by = auth.uid()
  where id = p_allocation_id;

  insert into public.trip_budget_payment_events (
    allocation_id, trip_id, user_id, actor_id, action, amount_paise
  ) values (
    v_allocation.id, v_allocation.trip_id, v_allocation.user_id, auth.uid(),
    'OUTSIDE_PAYMENT_CONFIRMED', v_allocation.amount_paise
  );
end;
$$;
revoke all on function public.confirm_trip_budget_external_payment(uuid) from public, anon;
grant execute on function public.confirm_trip_budget_external_payment(uuid) to authenticated;
