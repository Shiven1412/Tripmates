-- Add agency verification and beta entitlements without removing existing data.
-- Apply after 20261031_customer_finance_actions.sql.

alter table public.profiles
  add column if not exists account_status text not null default 'ACTIVE'
  check (account_status in ('ACTIVE', 'SUSPENDED'));

create or replace function public.prevent_profile_privilege_changes()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if tg_op = 'INSERT' and auth.uid() = new.id then
    new.role := 'USER';
    new.identity_verified := false;
    new.upi_verified := false;
    new.account_status := 'ACTIVE';
  elsif tg_op = 'UPDATE' and auth.uid() = old.id then
    if new.role is distinct from old.role
      or new.identity_verified is distinct from old.identity_verified
      or new.upi_verified is distinct from old.upi_verified
      or new.account_status is distinct from old.account_status then
      raise exception 'Privileged profile fields can only be changed by an authorized server process.'
        using errcode = '42501';
    end if;
  end if;

  return new;
end;
$$;
drop trigger if exists prevent_profile_privilege_changes on public.profiles;
create trigger prevent_profile_privilege_changes
  before insert or update of role, identity_verified, upi_verified, account_status on public.profiles
  for each row execute function public.prevent_profile_privilege_changes();

create or replace function public.is_platform_admin()
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1 from public.profiles
    where id = auth.uid() and role = 'ADMIN' and account_status = 'ACTIVE'
  );
$$;
revoke all on function public.is_platform_admin() from public, anon;
grant execute on function public.is_platform_admin() to authenticated;

create or replace function public.is_active_account()
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1 from public.profiles
    where id = auth.uid() and account_status = 'ACTIVE'
  );
$$;
revoke all on function public.is_active_account() from public, anon;
grant execute on function public.is_active_account() to authenticated;

alter table public.organizer_applications
  drop constraint if exists organizer_applications_status_check;
alter table public.organizer_applications
  add constraint organizer_applications_status_check
  check (status in ('PENDING', 'APPROVED', 'REJECTED', 'NEEDS_INFORMATION', 'SUSPENDED'));

alter table public.admin_review_audit
  drop constraint if exists admin_review_audit_review_type_check;
alter table public.admin_review_audit
  add constraint admin_review_audit_review_type_check
  check (review_type in ('IDENTITY', 'ORGANIZER', 'AGENCY', 'ACCOUNT'));

alter table public.admin_workflow_audit
  drop constraint if exists admin_workflow_audit_workflow_check;
alter table public.admin_workflow_audit
  add constraint admin_workflow_audit_workflow_check
  check (workflow in ('SUPPORT', 'ABUSE', 'DISPUTE', 'RISK', 'FINANCE', 'AGENCY', 'ACCOUNT', 'ORGANIZER'));

create table if not exists public.organizer_annual_trip_usage (
  organizer_id uuid not null references public.profiles(id) on delete cascade,
  calendar_year integer not null check (calendar_year between 2000 and 9999),
  published_count integer not null default 0 check (published_count >= 0),
  updated_at timestamptz not null default now(),
  primary key (organizer_id, calendar_year)
);
alter table public.organizer_annual_trip_usage enable row level security;
revoke all on public.organizer_annual_trip_usage from public, anon, authenticated;
grant all on public.organizer_annual_trip_usage to service_role;

insert into public.organizer_annual_trip_usage (organizer_id, calendar_year, published_count)
select ledger.creator_id,
       extract(year from ledger.published_at at time zone 'Asia/Kolkata')::integer,
       count(*)::integer
from public.creator_publication_ledger ledger
where ledger.published_at >= (
    date_trunc('year', now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata'
  )
  and ledger.published_at < (
    (date_trunc('year', now() at time zone 'Asia/Kolkata') + interval '1 year') at time zone 'Asia/Kolkata'
  )
group by ledger.creator_id, extract(year from ledger.published_at at time zone 'Asia/Kolkata')::integer
on conflict (organizer_id, calendar_year) do update
set published_count = greatest(organizer_annual_trip_usage.published_count, excluded.published_count),
    updated_at = now();

create table if not exists public.agency_profiles (
  id uuid primary key,
  owner_user_id uuid not null unique references public.profiles(id),
  legal_business_name text not null check (char_length(trim(legal_business_name)) between 2 and 200),
  display_name text not null check (char_length(trim(display_name)) between 2 and 120),
  gstin text not null check (gstin ~ '^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$'),
  pan_or_business_id text check (pan_or_business_id is null or char_length(trim(pan_or_business_id)) between 5 and 40),
  business_registration_id text check (business_registration_id is null or char_length(trim(business_registration_id)) between 2 and 100),
  registered_address text not null check (char_length(trim(registered_address)) between 10 and 1000),
  representative_name text not null check (char_length(trim(representative_name)) between 2 and 160),
  business_email text not null check (business_email ~* '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$'),
  business_phone text not null check (char_length(trim(business_phone)) between 7 and 32),
  website text check (website is null or (char_length(website) <= 2048 and website ~* '^https?://')),
  social_links text[] not null default '{}',
  terms_accepted_at timestamptz not null,
  status text not null default 'PENDING' check (status in ('PENDING', 'APPROVED', 'REJECTED', 'NEEDS_INFORMATION', 'SUSPENDED')),
  reviewer_note text check (reviewer_note is null or char_length(reviewer_note) <= 1000),
  submitted_at timestamptz not null default now(),
  reviewed_at timestamptz,
  reviewed_by uuid references public.profiles(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists agency_profiles_status_submitted_idx
  on public.agency_profiles(status, submitted_at);
create index if not exists agency_profiles_owner_idx
  on public.agency_profiles(owner_user_id);
alter table public.agency_profiles enable row level security;
revoke all on public.agency_profiles from public, anon, authenticated;
grant select on public.agency_profiles to authenticated;
drop policy if exists "Agency representatives and admins can read agency profiles" on public.agency_profiles;
create policy "Agency representatives and admins can read agency profiles"
  on public.agency_profiles for select to authenticated
  using (owner_user_id = auth.uid() or public.is_platform_admin());

create table if not exists public.agency_representatives (
  agency_id uuid not null references public.agency_profiles(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  access_role text not null default 'OWNER' check (access_role in ('OWNER', 'ADMIN', 'STAFF')),
  active boolean not null default true,
  created_at timestamptz not null default now(),
  primary key (agency_id, user_id)
);
create index if not exists agency_representatives_user_idx
  on public.agency_representatives(user_id, active);
alter table public.agency_representatives enable row level security;
revoke all on public.agency_representatives from public, anon, authenticated;
grant select on public.agency_representatives to authenticated;
drop policy if exists "Representatives can read their agency memberships" on public.agency_representatives;
create policy "Representatives can read their agency memberships"
  on public.agency_representatives for select to authenticated
  using (user_id = auth.uid() or public.is_platform_admin());

create or replace function public.is_agency_representative(p_agency_id uuid, p_user_id uuid default auth.uid())
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1
    from public.agency_representatives representative
    join public.profiles profile on profile.id = representative.user_id
    where representative.agency_id = p_agency_id
      and representative.user_id = p_user_id
      and representative.active
      and profile.account_status = 'ACTIVE'
  );
$$;
revoke all on function public.is_agency_representative(uuid, uuid) from public, anon;
grant execute on function public.is_agency_representative(uuid, uuid) to authenticated;
drop policy if exists "Agency representatives and admins can read agency profiles" on public.agency_profiles;
create policy "Agency representatives and admins can read agency profiles"
  on public.agency_profiles for select to authenticated
  using (public.is_agency_representative(id) or public.is_platform_admin());

create table if not exists public.agency_applications (
  id uuid primary key default gen_random_uuid(),
  agency_id uuid not null references public.agency_profiles(id) on delete cascade,
  submitted_by uuid not null references public.profiles(id),
  status text not null default 'PENDING' check (status in ('PENDING', 'APPROVED', 'REJECTED', 'NEEDS_INFORMATION')),
  reviewer_note text check (reviewer_note is null or char_length(reviewer_note) <= 1000),
  submitted_at timestamptz not null default now(),
  reviewed_at timestamptz,
  reviewed_by uuid references public.profiles(id)
);
create index if not exists agency_applications_status_submitted_idx
  on public.agency_applications(status, submitted_at);
create index if not exists agency_applications_agency_submitted_idx
  on public.agency_applications(agency_id, submitted_at desc);
alter table public.agency_applications enable row level security;
revoke all on public.agency_applications from public, anon, authenticated;
grant select on public.agency_applications to authenticated;
drop policy if exists "Agency applicants and admins can read applications" on public.agency_applications;
create policy "Agency applicants and admins can read applications"
  on public.agency_applications for select to authenticated
  using (submitted_by = auth.uid() or public.is_agency_representative(agency_id) or public.is_platform_admin());

create table if not exists public.agency_verifications (
  id uuid primary key default gen_random_uuid(),
  agency_id uuid not null references public.agency_profiles(id) on delete cascade,
  application_id uuid not null references public.agency_applications(id) on delete cascade,
  document_type text not null check (document_type in ('BUSINESS_REGISTRATION', 'GST_CERTIFICATE', 'PAN', 'OTHER')),
  storage_path text not null unique,
  original_file_name text not null check (char_length(original_file_name) between 1 and 200),
  uploaded_by uuid not null references public.profiles(id),
  status text not null default 'PENDING' check (status in ('PENDING', 'APPROVED', 'REJECTED')),
  reviewer_note text check (reviewer_note is null or char_length(reviewer_note) <= 1000),
  submitted_at timestamptz not null default now(),
  reviewed_at timestamptz,
  reviewed_by uuid references public.profiles(id),
  check (storage_path like uploaded_by::text || '/' || agency_id::text || '/%')
);
create index if not exists agency_verifications_application_idx
  on public.agency_verifications(application_id, submitted_at);
alter table public.agency_verifications enable row level security;
revoke all on public.agency_verifications from public, anon, authenticated;
grant select on public.agency_verifications to authenticated;
drop policy if exists "Agency representatives and admins can read verification metadata" on public.agency_verifications;
create policy "Agency representatives and admins can read verification metadata"
  on public.agency_verifications for select to authenticated
  using (public.is_agency_representative(agency_id) or public.is_platform_admin());

create table if not exists public.agency_subscription_plans (
  id uuid primary key default gen_random_uuid(),
  plan_code text not null unique check (plan_code in ('STARTER', 'GROWTH', 'PRO')),
  name text not null check (char_length(trim(name)) between 2 and 80),
  price_amount numeric(12, 2) check (price_amount is null or price_amount >= 0),
  currency text not null default 'INR' check (currency ~ '^[A-Z]{3}$'),
  publication_limit integer check (publication_limit is null or publication_limit > 0),
  active boolean not null default false,
  billing_enabled boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.agency_subscription_plans enable row level security;
revoke all on public.agency_subscription_plans from public, anon, authenticated;
grant select on public.agency_subscription_plans to authenticated;
grant all on public.agency_subscription_plans to service_role;
drop policy if exists "Agencies can read active plans" on public.agency_subscription_plans;
create policy "Agencies can read active plans"
  on public.agency_subscription_plans for select to authenticated
  using (active or public.is_platform_admin());
insert into public.agency_subscription_plans (plan_code, name, active, billing_enabled)
values ('STARTER', 'Starter', false, false), ('GROWTH', 'Growth', false, false), ('PRO', 'Pro', false, false)
on conflict (plan_code) do nothing;

create table if not exists public.agency_subscriptions (
  id uuid primary key default gen_random_uuid(),
  agency_id uuid not null references public.agency_profiles(id) on delete cascade,
  plan_id uuid not null references public.agency_subscription_plans(id),
  status text not null check (status in ('PENDING', 'ACTIVE', 'PAST_DUE', 'CANCELLED', 'EXPIRED')),
  starts_at timestamptz not null,
  expires_at timestamptz not null,
  provider text check (provider is null or provider in ('RAZORPAY')),
  provider_subscription_id text unique,
  billing_enabled boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (expires_at > starts_at)
);
create index if not exists agency_subscriptions_entitlement_idx
  on public.agency_subscriptions(agency_id, status, expires_at desc);
alter table public.agency_subscriptions enable row level security;
revoke all on public.agency_subscriptions from public, anon, authenticated;
grant select on public.agency_subscriptions to authenticated;
grant all on public.agency_subscriptions to service_role;
drop policy if exists "Agency representatives and admins can read subscriptions" on public.agency_subscriptions;
create policy "Agency representatives and admins can read subscriptions"
  on public.agency_subscriptions for select to authenticated
  using (public.is_agency_representative(agency_id) or public.is_platform_admin());

create table if not exists public.agency_entitlements (
  id uuid primary key default gen_random_uuid(),
  agency_id uuid not null references public.agency_profiles(id) on delete cascade,
  entitlement_type text not null check (entitlement_type in ('BETA', 'SUBSCRIPTION')),
  plan_id uuid references public.agency_subscription_plans(id),
  publication_limit integer not null check (publication_limit > 0),
  starts_at timestamptz not null default now(),
  expires_at timestamptz,
  active boolean not null default true,
  billing_enabled boolean not null default false,
  created_at timestamptz not null default now(),
  check (expires_at is null or expires_at > starts_at),
  check ((entitlement_type = 'BETA' and plan_id is null and billing_enabled = false)
      or (entitlement_type = 'SUBSCRIPTION' and plan_id is not null))
);
create index if not exists agency_entitlements_active_idx
  on public.agency_entitlements(agency_id, active, expires_at desc);
create unique index if not exists agency_entitlements_one_active_beta_idx
  on public.agency_entitlements(agency_id) where entitlement_type = 'BETA' and active;
alter table public.agency_entitlements enable row level security;
revoke all on public.agency_entitlements from public, anon, authenticated;
grant select on public.agency_entitlements to authenticated;
grant all on public.agency_entitlements to service_role;
drop policy if exists "Agency representatives and admins can read entitlements" on public.agency_entitlements;
create policy "Agency representatives and admins can read entitlements"
  on public.agency_entitlements for select to authenticated
  using (public.is_agency_representative(agency_id) or public.is_platform_admin());

create table if not exists public.agency_annual_trip_usage (
  agency_id uuid not null references public.agency_profiles(id) on delete cascade,
  calendar_year integer not null check (calendar_year between 2000 and 9999),
  published_count integer not null default 0 check (published_count >= 0),
  updated_at timestamptz not null default now(),
  primary key (agency_id, calendar_year)
);
alter table public.agency_annual_trip_usage enable row level security;
revoke all on public.agency_annual_trip_usage from public, anon, authenticated;
grant all on public.agency_annual_trip_usage to service_role;

create table if not exists public.agency_publication_ledger (
  id uuid primary key default gen_random_uuid(),
  agency_id uuid not null references public.agency_profiles(id) on delete cascade,
  trip_id uuid not null unique,
  entitlement_id uuid not null references public.agency_entitlements(id),
  published_by uuid not null references public.profiles(id),
  published_at timestamptz not null default now()
);
create index if not exists agency_publication_ledger_usage_idx
  on public.agency_publication_ledger(agency_id, published_at desc);
alter table public.agency_publication_ledger enable row level security;
revoke all on public.agency_publication_ledger from public, anon, authenticated;
grant all on public.agency_publication_ledger to service_role;

alter table public.trips
  add column if not exists publisher_agency_id uuid references public.agency_profiles(id);
create index if not exists trips_publisher_agency_created_idx
  on public.trips(publisher_agency_id, created_at desc)
  where publisher_agency_id is not null;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('agency-verification', 'agency-verification', false, 10485760,
        array['application/pdf', 'image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do update
set public = false,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "Agency applicants can upload private verification documents" on storage.objects;
create policy "Agency applicants can upload private verification documents" on storage.objects
  for insert to authenticated
  with check (
    bucket_id = 'agency-verification'
    and (storage.foldername(name))[1] = auth.uid()::text
  );
drop policy if exists "Agency representatives and admins can read private documents" on storage.objects;
create policy "Agency representatives and admins can read private documents" on storage.objects
  for select to authenticated
  using (
    bucket_id = 'agency-verification'
    and (
      public.is_platform_admin()
      or exists (
        select 1 from public.agency_representatives representative
        where representative.active
          and representative.user_id = auth.uid()
          and representative.agency_id::text = (storage.foldername(name))[2]
      )
    )
  );
drop policy if exists "Applicants can remove unsubmitted private documents" on storage.objects;
create policy "Applicants can remove unsubmitted private documents" on storage.objects
  for delete to authenticated
  using (
    bucket_id = 'agency-verification'
    and (storage.foldername(name))[1] = auth.uid()::text
    and not exists (
      select 1 from public.agency_verifications verification
      where verification.storage_path = name
    )
  );

create or replace view public.agency_public_profiles with (security_barrier = true) as
select id, display_name, website, social_links, created_at
from public.agency_profiles
where status = 'APPROVED';
grant select on public.agency_public_profiles to authenticated;

create or replace function public.can_publish_individual(p_user_id uuid default auth.uid())
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1
    from public.profiles profile
    join public.organizer_applications application on application.user_id = profile.id
    where profile.id = p_user_id
      and profile.role = 'TRAVEL_AGENT'
      and profile.account_status = 'ACTIVE'
      and application.status = 'APPROVED'
  );
$$;
revoke all on function public.can_publish_individual(uuid) from public, anon;
grant execute on function public.can_publish_individual(uuid) to authenticated;

drop policy if exists "Users can create trips as themselves" on public.trips;
create policy "Users can create trips as themselves" on public.trips
  for insert to authenticated
  with check (
    created_by = auth.uid()
    and (
      (publisher_agency_id is null and public.can_publish_individual(auth.uid()))
      or (
        publisher_agency_id is not null
        and public.is_agency_representative(publisher_agency_id)
        and exists (
          select 1 from public.agency_profiles agency
          where agency.id = publisher_agency_id and agency.status = 'APPROVED'
        )
      )
    )
  );
drop policy if exists "Owners can update their trips" on public.trips;
create policy "Owners can update their trips" on public.trips
  for update to authenticated
  using (created_by = auth.uid())
  with check (
    created_by = auth.uid()
    and (
      (publisher_agency_id is null and public.can_publish_individual(auth.uid()))
      or (
        publisher_agency_id is not null
        and public.is_agency_representative(publisher_agency_id)
        and exists (
          select 1 from public.agency_profiles agency
          where agency.id = publisher_agency_id and agency.status = 'APPROVED'
        )
      )
    )
  );

create or replace function public.get_individual_trip_allowance()
returns table (calendar_year integer, published_count integer, publication_limit integer, remaining integer)
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_year integer := extract(year from now() at time zone 'Asia/Kolkata')::integer;
  v_count integer;
begin
  if auth.uid() is null or not public.can_publish_individual(auth.uid()) then
    raise exception 'Only approved, active individual organizers can view this allowance.' using errcode = '42501';
  end if;
  select usage.published_count into v_count
  from public.organizer_annual_trip_usage usage
  where usage.organizer_id = auth.uid() and usage.calendar_year = v_year;
  return query select v_year, coalesce(v_count, 0), 3, greatest(3 - coalesce(v_count, 0), 0);
end;
$$;
revoke all on function public.get_individual_trip_allowance() from public, anon;
grant execute on function public.get_individual_trip_allowance() to authenticated;

create or replace function public.get_agency_trip_allowance(p_agency_id uuid)
returns table (calendar_year integer, published_count integer, publication_limit integer, remaining integer)
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_year integer := extract(year from now() at time zone 'Asia/Kolkata')::integer;
  v_count integer;
  v_limit integer;
begin
  if auth.uid() is null
    or (not public.is_agency_representative(p_agency_id) and not public.is_platform_admin()) then
    raise exception 'Only authorized agency representatives can view this allowance.' using errcode = '42501';
  end if;
  select entitlement.publication_limit into v_limit
  from public.agency_entitlements entitlement
  where entitlement.agency_id = p_agency_id
    and entitlement.entitlement_type = 'BETA'
    and entitlement.active
    and entitlement.starts_at <= now()
    and (entitlement.expires_at is null or entitlement.expires_at > now())
  order by entitlement.starts_at desc
  limit 1;
  select usage.published_count into v_count
  from public.agency_annual_trip_usage usage
  where usage.agency_id = p_agency_id and usage.calendar_year = v_year;
  return query select v_year, coalesce(v_count, 0), coalesce(v_limit, 0),
    greatest(coalesce(v_limit, 0) - coalesce(v_count, 0), 0);
end;
$$;
revoke all on function public.get_agency_trip_allowance(uuid) from public, anon;
grant execute on function public.get_agency_trip_allowance(uuid) to authenticated;

create or replace function public.submit_organizer_application(
  p_organization_name text,
  p_experience text,
  p_website text default null
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  application_id uuid;
  applicant_role text;
  applicant_status text;
  applicant_name text;
  applicant_email text;
  normalized_website text := nullif(trim(p_website), '');
begin
  if auth.uid() is null then
    raise exception 'Sign in to apply for organizer access.' using errcode = '42501';
  end if;
  if char_length(trim(coalesce(p_organization_name, ''))) not between 2 and 160
    or char_length(trim(coalesce(p_experience, ''))) not between 50 and 2000
    or (normalized_website is not null and (char_length(normalized_website) > 2048 or normalized_website !~* '^https?://')) then
    raise exception 'Organizer application details are invalid.' using errcode = '22023';
  end if;

  select role, account_status, full_name, email
  into applicant_role, applicant_status, applicant_name, applicant_email
  from public.profiles where id = auth.uid();
  if not found then
    raise exception 'Complete your profile before applying.' using errcode = '23503';
  end if;
  if applicant_role <> 'USER' or applicant_status <> 'ACTIVE' then
    raise exception 'This account is not eligible to apply for organizer access.' using errcode = '42501';
  end if;

  insert into public.organizer_applications (
    user_id, applicant_name, contact_email, organization_name, experience, website,
    status, reviewer_note, submitted_at, reviewed_at, reviewed_by
  ) values (
    auth.uid(), applicant_name, applicant_email, trim(p_organization_name), trim(p_experience), normalized_website,
    'PENDING', null, now(), null, null
  )
  on conflict (user_id) do update
  set applicant_name = excluded.applicant_name,
      contact_email = excluded.contact_email,
      organization_name = excluded.organization_name,
      experience = excluded.experience,
      website = excluded.website,
      status = 'PENDING',
      reviewer_note = null,
      submitted_at = now(),
      reviewed_at = null,
      reviewed_by = null
  where public.organizer_applications.status in ('REJECTED', 'NEEDS_INFORMATION')
  returning id into application_id;

  if application_id is null then
    raise exception 'An organizer application is already pending, approved, or suspended.' using errcode = '23505';
  end if;
  return application_id;
end;
$$;
revoke all on function public.submit_organizer_application(text, text, text) from public, anon;
grant execute on function public.submit_organizer_application(text, text, text) to authenticated;

create or replace function public.review_organizer_application(
  p_application_id uuid,
  p_status text,
  p_note text default null
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  application_user_id uuid;
  previous_status text;
  normalized_note text := nullif(trim(p_note), '');
begin
  if not public.is_platform_admin() then
    raise exception 'Only platform administrators can review organizer applications.' using errcode = '42501';
  end if;
  if p_status not in ('APPROVED', 'REJECTED', 'NEEDS_INFORMATION')
    or (normalized_note is not null and char_length(normalized_note) > 500)
    or (p_status in ('REJECTED', 'NEEDS_INFORMATION') and char_length(coalesce(normalized_note, '')) < 3) then
    raise exception 'Organizer review decision is invalid.' using errcode = '22023';
  end if;

  select user_id, status into application_user_id, previous_status
  from public.organizer_applications where id = p_application_id for update;
  if not found or previous_status <> 'PENDING' then
    raise exception 'This organizer application is no longer pending.' using errcode = 'P0002';
  end if;
  if application_user_id = auth.uid() then
    raise exception 'Administrators cannot review their own organizer application.' using errcode = '42501';
  end if;

  update public.organizer_applications
  set status = p_status, reviewer_note = normalized_note, reviewed_at = now(), reviewed_by = auth.uid()
  where id = p_application_id;

  if p_status = 'APPROVED' then
    update public.profiles
    set role = 'TRAVEL_AGENT', updated_at = now()
    where id = application_user_id;
  end if;

  insert into public.admin_review_audit (
    review_type, subject_id, actor_id, previous_status, new_status, reviewer_note
  ) values ('ORGANIZER', p_application_id, auth.uid(), previous_status, p_status, normalized_note);
  if p_status = 'NEEDS_INFORMATION' then
    insert into public.admin_workflow_audit (
      actor_id, workflow, action, target_id, reason, previous_value, new_value
    ) values (
      auth.uid(), 'ORGANIZER', 'INFORMATION_REQUESTED', p_application_id, normalized_note,
      jsonb_build_object('status', previous_status), jsonb_build_object('status', p_status)
    );
  end if;
end;
$$;
revoke all on function public.review_organizer_application(uuid, text, text) from public, anon;
grant execute on function public.review_organizer_application(uuid, text, text) to authenticated;

create or replace function public.enforce_creator_publication_entitlement()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  was_public boolean := false;
  will_be_public boolean;
  v_year integer := extract(year from now() at time zone 'Asia/Kolkata')::integer;
  v_count integer;
  v_limit integer;
  v_entitlement_id uuid;
begin
  if tg_op = 'UPDATE' then
    was_public := old.status in ('OPEN', 'FULL') and old.visibility = 'PUBLIC';
    if was_public and new.status in ('OPEN', 'FULL') and new.visibility = 'PUBLIC'
      and new.publisher_agency_id is distinct from old.publisher_agency_id then
      raise exception 'The publisher cannot be changed after a trip is published.' using errcode = '42501';
    end if;
  end if;
  will_be_public := new.status in ('OPEN', 'FULL') and new.visibility = 'PUBLIC';
  if not will_be_public or was_public then
    return new;
  end if;

  if new.publisher_agency_id is null then
    if not public.can_publish_individual(new.created_by) then
      raise exception 'Only approved, active individual organizers can publish trips.' using errcode = '42501';
    end if;

    perform 1 from public.profiles where id = new.created_by for update;
    if not found then
      raise exception 'Trip creator profile not found.' using errcode = '23503';
    end if;
    if exists (
      select 1 from public.creator_publication_ledger ledger
      where ledger.trip_id = new.id
    ) then
      return new;
    end if;

    insert into public.organizer_annual_trip_usage (organizer_id, calendar_year, published_count)
    values (new.created_by, v_year, 1)
    on conflict (organizer_id, calendar_year) do update
      set published_count = organizer_annual_trip_usage.published_count + 1,
          updated_at = now()
      where organizer_annual_trip_usage.published_count < 3
    returning published_count into v_count;
    if v_count is null then
      raise exception 'Your three free trips for this calendar year have been used. Subscription upgrades are coming soon.' using errcode = 'P0001';
    end if;
    insert into public.creator_publication_ledger (creator_id, trip_id, subscription_id)
    values (new.created_by, new.id, null);
    return new;
  end if;

  if not public.is_agency_representative(new.publisher_agency_id, new.created_by) then
    raise exception 'Only an active agency representative can publish for this agency.' using errcode = '42501';
  end if;
  perform 1 from public.agency_profiles
  where id = new.publisher_agency_id and status = 'APPROVED'
  for update;
  if not found then
    raise exception 'The agency is not approved and active.' using errcode = '42501';
  end if;
  if exists (
    select 1 from public.agency_publication_ledger ledger
    where ledger.trip_id = new.id
  ) then
    return new;
  end if;

  select entitlement.id, entitlement.publication_limit
  into v_entitlement_id, v_limit
  from public.agency_entitlements entitlement
  where entitlement.agency_id = new.publisher_agency_id
    and entitlement.entitlement_type = 'BETA'
    and entitlement.active
    and entitlement.starts_at <= now()
    and (entitlement.expires_at is null or entitlement.expires_at > now())
  order by entitlement.starts_at desc
  limit 1;
  if v_entitlement_id is null then
    raise exception 'This agency has no active beta publishing entitlement.' using errcode = 'P0001';
  end if;

  insert into public.agency_annual_trip_usage (agency_id, calendar_year, published_count)
  values (new.publisher_agency_id, v_year, 1)
  on conflict (agency_id, calendar_year) do update
    set published_count = agency_annual_trip_usage.published_count + 1,
        updated_at = now()
    where agency_annual_trip_usage.published_count < v_limit
  returning published_count into v_count;
  if v_count is null then
    raise exception 'This agency has reached its beta publishing limit for the calendar year.' using errcode = 'P0001';
  end if;
  insert into public.agency_publication_ledger (agency_id, trip_id, entitlement_id, published_by)
  values (new.publisher_agency_id, new.id, v_entitlement_id, new.created_by);
  return new;
end;
$$;
revoke all on function public.enforce_creator_publication_entitlement() from public, anon, authenticated;
drop trigger if exists enforce_creator_publication_entitlement on public.trips;
create trigger enforce_creator_publication_entitlement
  after insert or update of status, visibility, publisher_agency_id on public.trips
  for each row execute function public.enforce_creator_publication_entitlement();

create or replace function public.submit_agency_application(
  p_agency_id uuid,
  p_legal_business_name text,
  p_display_name text,
  p_gstin text,
  p_pan_or_business_id text,
  p_business_registration_id text,
  p_registered_address text,
  p_representative_name text,
  p_business_email text,
  p_business_phone text,
  p_website text,
  p_social_links text[],
  p_terms_accepted boolean,
  p_documents jsonb
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_existing public.agency_profiles%rowtype;
  v_application_id uuid;
  v_document jsonb;
  v_path text;
  v_document_type text;
  v_file_name text;
  v_has_registration_proof boolean := false;
begin
  if auth.uid() is null then
    raise exception 'Sign in to apply for agency verification.' using errcode = '42501';
  end if;
  if p_terms_accepted is distinct from true
    or char_length(trim(coalesce(p_legal_business_name, ''))) not between 2 and 200
    or char_length(trim(coalesce(p_display_name, ''))) not between 2 and 120
    or coalesce(p_gstin, '') !~ '^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$'
    or (nullif(trim(p_pan_or_business_id), '') is not null
      and char_length(trim(p_pan_or_business_id)) not between 5 and 40)
    or (nullif(trim(p_business_registration_id), '') is not null
      and char_length(trim(p_business_registration_id)) not between 2 and 100)
    or char_length(trim(coalesce(p_registered_address, ''))) not between 10 and 1000
    or char_length(trim(coalesce(p_representative_name, ''))) not between 2 and 160
    or coalesce(p_business_email, '') !~* '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$'
    or char_length(trim(coalesce(p_business_phone, ''))) not between 7 and 32
    or (nullif(trim(p_website), '') is not null
      and (char_length(trim(p_website)) > 2048 or trim(p_website) !~* '^https?://')) then
    raise exception 'Agency application details are invalid.' using errcode = '22023';
  end if;
  if jsonb_typeof(p_documents) is distinct from 'array'
    or jsonb_array_length(p_documents) not between 1 and 10 then
    raise exception 'Upload one to ten business verification documents.' using errcode = '22023';
  end if;

  select * into v_existing from public.agency_profiles
  where id = p_agency_id
  for update;
  if found then
    if v_existing.owner_user_id <> auth.uid() or v_existing.status not in ('REJECTED', 'NEEDS_INFORMATION') then
      raise exception 'This agency is not eligible for a new application.' using errcode = '42501';
    end if;
    update public.agency_profiles
    set legal_business_name = trim(p_legal_business_name),
        display_name = trim(p_display_name),
        gstin = upper(trim(p_gstin)),
        pan_or_business_id = nullif(upper(trim(p_pan_or_business_id)), ''),
        business_registration_id = nullif(trim(p_business_registration_id), ''),
        registered_address = trim(p_registered_address),
        representative_name = trim(p_representative_name),
        business_email = lower(trim(p_business_email)),
        business_phone = trim(p_business_phone),
        website = nullif(trim(p_website), ''),
        social_links = coalesce(p_social_links, '{}'),
        terms_accepted_at = now(),
        status = 'PENDING',
        reviewer_note = null,
        submitted_at = now(),
        reviewed_at = null,
        reviewed_by = null,
        updated_at = now()
    where id = p_agency_id;
  else
    if exists (
      select 1 from public.agency_profiles
      where owner_user_id = auth.uid() and status in ('PENDING', 'APPROVED', 'SUSPENDED')
    ) then
      raise exception 'An agency application is already pending, approved, or suspended for this account.' using errcode = '23505';
    end if;
    insert into public.agency_profiles (
      id, owner_user_id, legal_business_name, display_name, gstin, pan_or_business_id,
      business_registration_id, registered_address, representative_name, business_email,
      business_phone, website, social_links, terms_accepted_at
    ) values (
      p_agency_id, auth.uid(), trim(p_legal_business_name), trim(p_display_name), upper(trim(p_gstin)),
      nullif(upper(trim(p_pan_or_business_id)), ''), nullif(trim(p_business_registration_id), ''),
      trim(p_registered_address), trim(p_representative_name), lower(trim(p_business_email)),
      trim(p_business_phone), nullif(trim(p_website), ''), coalesce(p_social_links, '{}'), now()
    );
    insert into public.agency_representatives (agency_id, user_id, access_role)
    values (p_agency_id, auth.uid(), 'OWNER');
  end if;

  insert into public.agency_applications (agency_id, submitted_by)
  values (p_agency_id, auth.uid())
  returning id into v_application_id;

  for v_document in select value from jsonb_array_elements(p_documents)
  loop
    v_path := v_document ->> 'storage_path';
    v_document_type := v_document ->> 'document_type';
    v_file_name := v_document ->> 'original_file_name';
    if v_document_type not in ('BUSINESS_REGISTRATION', 'GST_CERTIFICATE', 'PAN', 'OTHER')
      or char_length(coalesce(v_file_name, '')) not between 1 and 200
      or v_path is null
      or v_path not like auth.uid()::text || '/' || p_agency_id::text || '/%'
      or not exists (
        select 1 from storage.objects object
        where object.bucket_id = 'agency-verification' and object.name = v_path
      ) then
      raise exception 'One or more uploaded verification documents are invalid.' using errcode = '22023';
    end if;
    if v_document_type = 'BUSINESS_REGISTRATION' then
      v_has_registration_proof := true;
    end if;
    insert into public.agency_verifications (
      agency_id, application_id, document_type, storage_path, original_file_name, uploaded_by
    ) values (
      p_agency_id, v_application_id, v_document_type, v_path, v_file_name, auth.uid()
    );
  end loop;
  if not v_has_registration_proof then
    raise exception 'A business registration proof document is required.' using errcode = '22023';
  end if;
  return v_application_id;
end;
$$;
revoke all on function public.submit_agency_application(uuid, text, text, text, text, text, text, text, text, text, text, text[], boolean, jsonb) from public, anon;
grant execute on function public.submit_agency_application(uuid, text, text, text, text, text, text, text, text, text, text, text[], boolean, jsonb) to authenticated;

create or replace function public.review_agency_application(
  p_application_id uuid,
  p_status text,
  p_note text default null,
  p_beta_publication_limit integer default 3
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_application public.agency_applications%rowtype;
  v_agency public.agency_profiles%rowtype;
  v_note text := nullif(trim(p_note), '');
begin
  if not public.is_platform_admin() then
    raise exception 'Only platform administrators can review agency applications.' using errcode = '42501';
  end if;
  if p_status not in ('APPROVED', 'REJECTED', 'NEEDS_INFORMATION')
    or (v_note is not null and char_length(v_note) > 1000)
    or (p_status in ('REJECTED', 'NEEDS_INFORMATION') and char_length(coalesce(v_note, '')) < 3)
    or (p_status = 'APPROVED' and (p_beta_publication_limit is null or p_beta_publication_limit not between 1 and 100)) then
    raise exception 'Agency review decision or beta allowance is invalid.' using errcode = '22023';
  end if;
  select * into v_application from public.agency_applications
  where id = p_application_id for update;
  if not found or v_application.status <> 'PENDING' then
    raise exception 'This agency application is no longer pending.' using errcode = 'P0002';
  end if;
  select * into v_agency from public.agency_profiles
  where id = v_application.agency_id for update;
  if not found or v_agency.owner_user_id = auth.uid() then
    raise exception 'Administrators cannot review their own agency application.' using errcode = '42501';
  end if;

  update public.agency_applications
  set status = p_status, reviewer_note = v_note, reviewed_at = now(), reviewed_by = auth.uid()
  where id = p_application_id;
  update public.agency_profiles
  set status = p_status, reviewer_note = v_note, reviewed_at = now(), reviewed_by = auth.uid(), updated_at = now()
  where id = v_agency.id;
  if p_status in ('APPROVED', 'REJECTED') then
    update public.agency_verifications
    set status = p_status, reviewer_note = v_note, reviewed_at = now(), reviewed_by = auth.uid()
    where application_id = p_application_id;
  end if;

  if p_status = 'APPROVED' then
    update public.agency_entitlements set active = false
    where agency_id = v_agency.id and entitlement_type = 'BETA' and active;
    insert into public.agency_entitlements (
      agency_id, entitlement_type, publication_limit, active, billing_enabled
    ) values (
      v_agency.id, 'BETA', p_beta_publication_limit, true, false
    );
  end if;

  insert into public.admin_review_audit (
    review_type, subject_id, actor_id, previous_status, new_status, reviewer_note
  ) values ('AGENCY', p_application_id, auth.uid(), 'PENDING', p_status, v_note);
  insert into public.admin_workflow_audit (
    actor_id, workflow, action, target_id, reason, previous_value, new_value
  ) values (
    auth.uid(), 'AGENCY',
    case when p_status = 'NEEDS_INFORMATION' then 'INFORMATION_REQUESTED' else 'APPLICATION_REVIEWED' end,
    v_agency.id, coalesce(v_note, 'Agency application approved after manual document review.'),
    jsonb_build_object('status', v_agency.status),
    jsonb_build_object('status', p_status, 'beta_publication_limit', case when p_status = 'APPROVED' then p_beta_publication_limit else null end)
  );
end;
$$;
revoke all on function public.review_agency_application(uuid, text, text, integer) from public, anon;
grant execute on function public.review_agency_application(uuid, text, text, integer) to authenticated;

create or replace function public.admin_set_agency_status(p_agency_id uuid, p_status text, p_reason text)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_agency public.agency_profiles%rowtype;
begin
  if not public.is_platform_admin() then
    raise exception 'Only platform administrators can change agency status.' using errcode = '42501';
  end if;
  if p_status not in ('APPROVED', 'SUSPENDED')
    or char_length(trim(coalesce(p_reason, ''))) not between 3 and 1000 then
    raise exception 'A valid agency status and reason are required.' using errcode = '22023';
  end if;
  select * into v_agency from public.agency_profiles where id = p_agency_id for update;
  if not found or v_agency.owner_user_id = auth.uid() then
    raise exception 'Agency not found or self-management is not permitted.' using errcode = '42501';
  end if;
  if (p_status = 'SUSPENDED' and v_agency.status <> 'APPROVED')
    or (p_status = 'APPROVED' and v_agency.status <> 'SUSPENDED') then
    raise exception 'Only approved agencies can be suspended, and only suspended agencies can be reinstated.' using errcode = 'P0002';
  end if;
  update public.agency_profiles
  set status = p_status, reviewer_note = trim(p_reason), reviewed_at = now(),
      reviewed_by = auth.uid(), updated_at = now()
  where id = p_agency_id;
  update public.agency_entitlements
  set active = (p_status = 'APPROVED')
  where agency_id = p_agency_id and entitlement_type = 'BETA'
    and (expires_at is null or expires_at > now());
  insert into public.admin_workflow_audit (
    actor_id, workflow, action, target_id, reason, previous_value, new_value
  ) values (
    auth.uid(), 'AGENCY', case when p_status = 'SUSPENDED' then 'AGENCY_SUSPENDED' else 'AGENCY_REINSTATED' end,
    p_agency_id, trim(p_reason), jsonb_build_object('status', v_agency.status),
    jsonb_build_object('status', p_status)
  );
end;
$$;
revoke all on function public.admin_set_agency_status(uuid, text, text) from public, anon;
grant execute on function public.admin_set_agency_status(uuid, text, text) to authenticated;

create or replace function public.admin_set_organizer_status(p_application_id uuid, p_action text, p_reason text)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_application public.organizer_applications%rowtype;
  v_new_status text;
begin
  if not public.is_platform_admin() then
    raise exception 'Only platform administrators can change organizer status.' using errcode = '42501';
  end if;
  if p_action not in ('SUSPEND', 'REINSTATE')
    or char_length(trim(coalesce(p_reason, ''))) not between 3 and 1000 then
    raise exception 'A valid organizer action and reason are required.' using errcode = '22023';
  end if;
  select * into v_application from public.organizer_applications where id = p_application_id for update;
  if not found or v_application.user_id = auth.uid() then
    raise exception 'Organizer application not found or self-management is not permitted.' using errcode = '42501';
  end if;
  if (p_action = 'SUSPEND' and v_application.status <> 'APPROVED')
    or (p_action = 'REINSTATE' and v_application.status <> 'SUSPENDED') then
    raise exception 'Only approved organizers can be suspended, and only suspended organizers can be reinstated.' using errcode = 'P0002';
  end if;
  v_new_status := case when p_action = 'SUSPEND' then 'SUSPENDED' else 'APPROVED' end;
  update public.organizer_applications
  set status = v_new_status, reviewer_note = trim(p_reason), reviewed_at = now(), reviewed_by = auth.uid()
  where id = p_application_id;
  update public.profiles
  set role = case when p_action = 'SUSPEND' then 'USER' else 'TRAVEL_AGENT' end,
      updated_at = now()
  where id = v_application.user_id;
  insert into public.admin_review_audit (
    review_type, subject_id, actor_id, previous_status, new_status, reviewer_note
  ) values ('ORGANIZER', p_application_id, auth.uid(), v_application.status, v_new_status, trim(p_reason));
  insert into public.admin_workflow_audit (
    actor_id, workflow, action, target_id, reason, previous_value, new_value
  ) values (
    auth.uid(), 'ORGANIZER', case when p_action = 'SUSPEND' then 'ORGANIZER_SUSPENDED' else 'ORGANIZER_REINSTATED' end,
    p_application_id, trim(p_reason), jsonb_build_object('status', v_application.status),
    jsonb_build_object('status', v_new_status)
  );
end;
$$;
revoke all on function public.admin_set_organizer_status(uuid, text, text) from public, anon;
grant execute on function public.admin_set_organizer_status(uuid, text, text) to authenticated;

create or replace function public.admin_set_account_status(p_user_id uuid, p_status text, p_reason text)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_previous_status text;
begin
  if not public.is_platform_admin() then
    raise exception 'Only platform administrators can change account status.' using errcode = '42501';
  end if;
  if p_status not in ('ACTIVE', 'SUSPENDED')
    or char_length(trim(coalesce(p_reason, ''))) not between 3 and 1000
    or p_user_id = auth.uid() then
    raise exception 'A valid account status, reason, and non-self target are required.' using errcode = '22023';
  end if;
  select account_status into v_previous_status from public.profiles where id = p_user_id for update;
  if not found then
    raise exception 'Account profile not found.' using errcode = 'P0002';
  end if;
  update public.profiles set account_status = p_status, updated_at = now() where id = p_user_id;
  insert into public.admin_workflow_audit (
    actor_id, workflow, action, target_id, reason, previous_value, new_value
  ) values (
    auth.uid(), 'ACCOUNT', case when p_status = 'SUSPENDED' then 'ACCOUNT_SUSPENDED' else 'ACCOUNT_REINSTATED' end,
    p_user_id, trim(p_reason), jsonb_build_object('status', v_previous_status),
    jsonb_build_object('status', p_status)
  );
end;
$$;
revoke all on function public.admin_set_account_status(uuid, text, text) from public, anon;
grant execute on function public.admin_set_account_status(uuid, text, text) to authenticated;

create table if not exists public.user_blocks (
  blocker_id uuid not null references public.profiles(id) on delete cascade,
  blocked_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (blocker_id, blocked_id),
  check (blocker_id <> blocked_id)
);

create index if not exists user_blocks_blocked_id_idx on public.user_blocks(blocked_id);
alter table public.user_blocks enable row level security;
drop policy if exists "Users can read their own blocks" on public.user_blocks;
create policy "Users can read their own blocks" on public.user_blocks
  for select to authenticated using (blocker_id = auth.uid());
revoke all on public.user_blocks from public, anon, authenticated;
grant select on public.user_blocks to authenticated;

create or replace function public.is_user_blocked(p_other_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select auth.uid() is not null and exists (
    select 1
    from public.user_blocks b
    where (b.blocker_id = auth.uid() and b.blocked_id = p_other_user_id)
       or (b.blocker_id = p_other_user_id and b.blocked_id = auth.uid())
  );
$$;
revoke all on function public.is_user_blocked(uuid) from public, anon;
grant execute on function public.is_user_blocked(uuid) to authenticated;

create or replace function public.block_user(p_user_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if auth.uid() is null or p_user_id is null or p_user_id = auth.uid() then
    raise exception 'Sign in and select another user to block.' using errcode = '22023';
  end if;
  if not exists (select 1 from public.profiles where id = p_user_id) then
    raise exception 'User profile not found.' using errcode = 'P0002';
  end if;
  insert into public.user_blocks (blocker_id, blocked_id)
  values (auth.uid(), p_user_id)
  on conflict (blocker_id, blocked_id) do nothing;
end;
$$;
revoke all on function public.block_user(uuid) from public, anon;
grant execute on function public.block_user(uuid) to authenticated;

create or replace function public.unblock_user(p_user_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if auth.uid() is null or p_user_id is null or p_user_id = auth.uid() then
    raise exception 'Sign in and select another user to unblock.' using errcode = '22023';
  end if;
  delete from public.user_blocks
  where blocker_id = auth.uid() and blocked_id = p_user_id;
end;
$$;
revoke all on function public.unblock_user(uuid) from public, anon;
grant execute on function public.unblock_user(uuid) to authenticated;

create or replace view public.my_blocked_users with (security_barrier = true) as
select p.id, p.full_name, p.avatar_url, b.created_at as blocked_at
from public.user_blocks b
join public.profiles p on p.id = b.blocked_id
where b.blocker_id = auth.uid();
grant select on public.my_blocked_users to authenticated;

create or replace function public.can_read_trip(p_trip_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select public.is_active_account() and exists (
    select 1
    from public.trips trip
    join public.profiles owner_profile on owner_profile.id = trip.created_by
    where trip.id = p_trip_id
      and (
        (
          trip.visibility = 'PUBLIC'
          and trip.status in ('OPEN', 'FULL')
          and owner_profile.account_status = 'ACTIVE'
          and not public.is_user_blocked(trip.created_by)
        )
        or trip.created_by = auth.uid()
        or public.is_approved_trip_member(trip.id, auth.uid())
      )
  );
$$;
revoke all on function public.can_read_trip(uuid) from public, anon;
grant execute on function public.can_read_trip(uuid) to authenticated;

drop policy if exists "Authenticated users can read open trips and their own trips" on public.trips;
create policy "Authenticated users can read open trips and their own trips" on public.trips
  for select to authenticated using (public.can_read_trip(id));

create or replace view public.public_profiles with (security_barrier = true) as
select id, full_name, age, avatar_url, city, bio, travel_personality, interests, budget, group_preference, lifestyle, identity_verified
from public.profiles
where profile_visibility = 'PUBLIC'
  and account_status = 'ACTIVE'
  and public.is_active_account()
  and not public.is_user_blocked(id);
grant select on public.public_profiles to authenticated;

create or replace view public.public_trip_groups with (security_barrier = true) as
select t.id, t.title, t.destination, t.description, t.category, t.start_date, t.end_date,
       t.created_by, t.status, t.visibility, t.trip_type, t.max_members, t.cover_image,
       t.activities, t.budget_accommodation, t.budget_transport, t.budget_food,
       t.budget_activities, t.budget_other,
       p.full_name as creator_name, p.avatar_url as creator_avatar, p.city as creator_city,
       (select count(*)::integer from public.trip_members tm
        where tm.trip_id = t.id and tm.status = 'APPROVED') as member_count,
       t.created_at
from public.trips t
join public.profiles p on p.id = t.created_by
where t.status = 'OPEN'
  and t.visibility = 'PUBLIC'
  and p.account_status = 'ACTIVE'
  and public.is_active_account()
  and not public.is_user_blocked(t.created_by);
grant select on public.public_trip_groups to authenticated;

drop policy if exists "Users can join or request their own trips" on public.trip_members;
create policy "Users can join or request their own trips" on public.trip_members
  for insert to authenticated
  with check (
    user_id = auth.uid()
    and exists (
      select 1 from public.profiles profile
      where profile.id = auth.uid() and profile.account_status = 'ACTIVE'
    )
    and not exists (
      select 1 from public.trips trip
      where trip.id = trip_id and public.is_user_blocked(trip.created_by)
    )
    and (
      (role = 'OWNER' and status = 'APPROVED' and public.is_trip_owner(trip_id, auth.uid()))
      or (role = 'MEMBER' and status = 'PENDING' and public.is_public_open_trip(trip_id))
    )
  );

drop policy if exists "Trip owners and pending members can update memberships" on public.trip_members;
create policy "Trip owners and pending members can update memberships" on public.trip_members
  for update to authenticated
  using (
    (
      user_id = auth.uid()
      and role = 'MEMBER'
      and status in ('PENDING', 'REJECTED')
      and exists (
        select 1 from public.profiles profile
        where profile.id = auth.uid() and profile.account_status = 'ACTIVE'
      )
      and not exists (
        select 1 from public.trips trip
        where trip.id = trip_id and public.is_user_blocked(trip.created_by)
      )
    )
    or (public.is_trip_owner(trip_id, auth.uid()) and not public.is_user_blocked(user_id))
  )
  with check (
    (
      user_id = auth.uid()
      and role = 'MEMBER'
      and status = 'PENDING'
      and exists (
        select 1 from public.profiles profile
        where profile.id = auth.uid() and profile.account_status = 'ACTIVE'
      )
      and not exists (
        select 1 from public.trips trip
        where trip.id = trip_id and public.is_user_blocked(trip.created_by)
      )
    )
    or (public.is_trip_owner(trip_id, auth.uid()) and not public.is_user_blocked(user_id))
  );

drop policy if exists "Active accounts only for trip access" on public.trips;
create policy "Active accounts only for trip access" on public.trips
  as restrictive for all to authenticated
  using (public.is_active_account())
  with check (public.is_active_account());
drop policy if exists "Active accounts only for trip membership" on public.trip_members;
create policy "Active accounts only for trip membership" on public.trip_members
  as restrictive for all to authenticated
  using (public.is_active_account())
  with check (public.is_active_account());
drop policy if exists "Active accounts only for requests" on public.travel_requests;
create policy "Active accounts only for requests" on public.travel_requests
  as restrictive for all to authenticated
  using (public.is_active_account())
  with check (public.is_active_account());
drop policy if exists "Active accounts only for direct messages" on public.direct_messages;
create policy "Active accounts only for direct messages" on public.direct_messages
  as restrictive for all to authenticated
  using (public.is_active_account())
  with check (public.is_active_account());
drop policy if exists "Active accounts only for group messages" on public.trip_messages;
create policy "Active accounts only for group messages" on public.trip_messages
  as restrictive for all to authenticated
  using (public.is_active_account())
  with check (public.is_active_account());

drop policy if exists "Users can read their requests" on public.travel_requests;
create policy "Users can read their requests" on public.travel_requests
  for select to authenticated
  using (
    (sender_id = auth.uid() and not public.is_user_blocked(recipient_id))
    or (recipient_id = auth.uid() and not public.is_user_blocked(sender_id))
  );
drop policy if exists "Users can send requests as themselves" on public.travel_requests;
create policy "Users can send requests as themselves" on public.travel_requests
  for insert to authenticated
  with check (
    sender_id = auth.uid()
    and sender_id <> recipient_id
    and not public.is_user_blocked(recipient_id)
  );
drop policy if exists "Recipients can respond to requests" on public.travel_requests;
create policy "Recipients can respond to requests" on public.travel_requests
  for update to authenticated
  using (
    recipient_id = auth.uid()
    and status = 'PENDING'
    and not public.is_user_blocked(sender_id)
  )
  with check (recipient_id = auth.uid());

drop policy if exists "Users can read their direct messages" on public.direct_messages;
create policy "Users can read their direct messages" on public.direct_messages
  for select to authenticated
  using (
    (sender_id = auth.uid() or recipient_id = auth.uid())
    and not public.is_user_blocked(
      case when sender_id = auth.uid() then recipient_id else sender_id end
    )
    and exists (
      select 1 from public.travel_requests request
      where request.request_type = 'MATCH'
        and request.status = 'APPROVED'
        and ((request.sender_id = direct_messages.sender_id and request.recipient_id = direct_messages.recipient_id)
          or (request.sender_id = direct_messages.recipient_id and request.recipient_id = direct_messages.sender_id))
    )
  );

drop policy if exists "Users can send direct messages as themselves" on public.direct_messages;
create policy "Users can send direct messages as themselves" on public.direct_messages
  for insert to authenticated
  with check (
    sender_id = auth.uid()
    and sender_id <> recipient_id
    and not public.is_user_blocked(recipient_id)
    and exists (
      select 1 from public.travel_requests request
      where request.request_type = 'MATCH'
        and request.status = 'APPROVED'
        and ((request.sender_id = direct_messages.sender_id and request.recipient_id = direct_messages.recipient_id)
          or (request.sender_id = direct_messages.recipient_id and request.recipient_id = direct_messages.sender_id))
    )
  );

-- This public view deliberately omits tax identifiers, registered addresses,
-- representative contact details, application status, and verification files.
