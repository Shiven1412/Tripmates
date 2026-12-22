-- Separate individual trip organizers from agency accounts. Identity provider
-- results are integration-only; raw Aadhaar/PAN values are never collected here.

alter table public.profiles
  drop constraint if exists profiles_role_check;
alter table public.profiles
  add constraint profiles_role_check
  check (role in ('USER', 'TRIP_ORGANIZER', 'TRAVEL_AGENT', 'ADMIN'));

alter table public.profiles
  add column if not exists account_classification text;

update public.profiles profile
set account_classification = case
  when exists (select 1 from public.agency_profiles agency where agency.owner_user_id = profile.id)
    or profile.account_type = 'AGENCY' then 'travel_agency'
  when exists (
    select 1 from public.organizer_applications application
    where application.user_id = profile.id and application.status = 'APPROVED'
  ) then 'trip_organizer'
  else 'traveler'
end
where account_classification is null;

alter table public.profiles
  alter column account_classification set default 'traveler',
  alter column account_classification set not null,
  drop constraint if exists profiles_account_classification_check;
alter table public.profiles
  add constraint profiles_account_classification_check
  check (account_classification in ('traveler', 'trip_organizer', 'travel_agency'));

-- Only convert roles that are explicitly backed by an approved organizer
-- application and have no agency account. Ambiguous records are left unchanged.
update public.profiles profile
set role = 'TRIP_ORGANIZER',
    account_classification = 'trip_organizer',
    updated_at = now()
where profile.role = 'TRAVEL_AGENT'
  and exists (
    select 1 from public.organizer_applications application
    where application.user_id = profile.id and application.status = 'APPROVED'
  )
  and not exists (
    select 1 from public.agency_profiles agency where agency.owner_user_id = profile.id
  );

update public.profiles profile
set account_classification = 'travel_agency'
where (profile.account_type = 'AGENCY'
    or exists (select 1 from public.agency_profiles agency where agency.owner_user_id = profile.id))
  and profile.account_classification <> 'travel_agency';

create or replace function public.prevent_profile_privilege_changes()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if tg_op = 'INSERT' then
    new.account_classification := case
      when coalesce(new.account_type, 'USER') = 'AGENCY' then 'travel_agency'
      else 'traveler'
    end;
    if auth.uid() = new.id then
      new.role := 'USER';
      new.identity_verified := false;
      new.upi_verified := false;
      new.account_status := 'ACTIVE';
      new.account_type := coalesce(new.account_type, 'USER');
      new.trust_score := 0;
      new.trust_score_version := 1;
    end if;
  elsif tg_op = 'UPDATE' and auth.uid() = old.id then
    if new.role is distinct from old.role
      or new.identity_verified is distinct from old.identity_verified
      or new.upi_verified is distinct from old.upi_verified
      or new.account_status is distinct from old.account_status
      or new.account_type is distinct from old.account_type
      or new.account_classification is distinct from old.account_classification
      or new.trust_score is distinct from old.trust_score
      or new.trust_score_version is distinct from old.trust_score_version then
      raise exception 'Privileged profile fields can only be changed by an authorized server process.'
        using errcode = '42501';
    end if;
  end if;
  return new;
end;
$$;
drop trigger if exists prevent_profile_privilege_changes on public.profiles;
create trigger prevent_profile_privilege_changes
  before insert or update of role, identity_verified, upi_verified, account_status,
    account_type, account_classification, trust_score, trust_score_version
  on public.profiles
  for each row execute function public.prevent_profile_privilege_changes();

create or replace view public.public_profiles with (security_barrier = true) as
select p.id, p.full_name, p.age, p.avatar_url, p.city, p.bio, p.travel_personality,
       p.interests, p.budget, p.group_preference, p.lifestyle, p.identity_verified,
       p.account_type, p.role, p.travel_prompts, p.account_classification
from public.profiles p
where p.profile_visibility = 'PUBLIC'
  and p.account_status = 'ACTIVE';
grant select on public.public_profiles to authenticated;

alter table public.organizer_applications
  alter column organization_name drop not null,
  alter column experience drop not null,
  drop constraint if exists organizer_applications_organization_name_check,
  drop constraint if exists organizer_applications_experience_check;

alter table public.organizer_applications
  add column if not exists has_previous_experience boolean not null default true,
  add column if not exists driving_relevant boolean not null default false;

create table if not exists public.organizer_private_details (
  application_id uuid primary key references public.organizer_applications(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  legal_name text not null check (char_length(trim(legal_name)) between 2 and 160),
  residential_address text not null check (char_length(trim(residential_address)) between 5 and 1000),
  registered_email text not null check (registered_email ~* '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$'),
  primary_mobile text not null check (char_length(trim(primary_mobile)) between 7 and 32),
  alternate_mobile text check (alternate_mobile is null or char_length(trim(alternate_mobile)) between 7 and 32),
  driving_relevant boolean not null default false,
  driving_verification_status text not null default 'NOT_REQUIRED'
    check (driving_verification_status in ('NOT_REQUIRED', 'PENDING', 'VERIFIED', 'FAILED')),
  has_previous_experience boolean not null default false,
  previous_trip_details text check (previous_trip_details is null or char_length(previous_trip_details) <= 2000),
  aadhaar_verification_status text not null default 'PENDING'
    check (aadhaar_verification_status in ('PENDING', 'VERIFIED', 'FAILED')),
  pan_verification_status text not null default 'PENDING'
    check (pan_verification_status in ('PENDING', 'VERIFIED', 'FAILED')),
  aadhaar_provider_reference text,
  pan_provider_reference text,
  declaration_at timestamptz not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((driving_relevant and driving_verification_status <> 'NOT_REQUIRED')
      or (not driving_relevant and driving_verification_status = 'NOT_REQUIRED'))
);
create index if not exists organizer_private_details_user_idx
  on public.organizer_private_details(user_id);
alter table public.organizer_private_details enable row level security;
revoke all on public.organizer_private_details from public, anon, authenticated;
grant select (
  application_id, user_id, legal_name, residential_address, registered_email,
  primary_mobile, alternate_mobile, driving_relevant, driving_verification_status,
  has_previous_experience, previous_trip_details, aadhaar_verification_status,
  pan_verification_status, declaration_at, created_at, updated_at
) on public.organizer_private_details to authenticated;
drop policy if exists "Applicants and admins can read organizer private details" on public.organizer_private_details;
create policy "Applicants and admins can read organizer private details"
  on public.organizer_private_details for select to authenticated
  using (user_id = auth.uid() or public.is_platform_admin());

create table if not exists public.organizer_application_history (
  id uuid primary key default gen_random_uuid(),
  application_id uuid not null references public.organizer_applications(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  event text not null check (event in (
    'APPLICATION_SUBMITTED', 'STATUS_CHANGED', 'IDENTITY_PROVIDER_RESULT',
    'EXPERIENCE_EVIDENCE_REVIEWED', 'ORGANIZER_SUSPENDED', 'ORGANIZER_REINSTATED'
  )),
  previous_status text,
  new_status text,
  reason text,
  metadata jsonb not null default '{}'::jsonb check (jsonb_typeof(metadata) = 'object'),
  actor_id uuid references public.profiles(id),
  source_audit_id uuid unique,
  created_at timestamptz not null default now()
);
create index if not exists organizer_application_history_application_created_idx
  on public.organizer_application_history(application_id, created_at desc);
alter table public.organizer_application_history enable row level security;
revoke all on public.organizer_application_history from public, anon, authenticated;
grant select on public.organizer_application_history to authenticated;
drop policy if exists "Applicants and admins can read organizer application history" on public.organizer_application_history;
create policy "Applicants and admins can read organizer application history"
  on public.organizer_application_history for select to authenticated
  using (user_id = auth.uid() or public.is_platform_admin());

insert into public.organizer_application_history (
  application_id, user_id, event, previous_status, new_status, reason, actor_id, source_audit_id, created_at
)
select audit.subject_id, application.user_id, 'STATUS_CHANGED', audit.previous_status,
       audit.new_status, audit.reviewer_note, audit.actor_id, audit.id, audit.created_at
from public.admin_review_audit audit
join public.organizer_applications application on application.id = audit.subject_id
where audit.review_type = 'ORGANIZER'
on conflict (source_audit_id) do nothing;

insert into public.organizer_application_history (
  application_id, user_id, event, new_status, created_at
)
select application.id, application.user_id, 'APPLICATION_SUBMITTED', application.status, application.submitted_at
from public.organizer_applications application
where not exists (
  select 1 from public.organizer_application_history history
  where history.application_id = application.id and history.event = 'APPLICATION_SUBMITTED'
);

insert into public.organizer_application_history (
  application_id, user_id, event, reason, actor_id, source_audit_id, created_at
)
select evidence.application_id, evidence.user_id, 'EXPERIENCE_EVIDENCE_REVIEWED',
       audit.reason, audit.actor_id, audit.id, audit.created_at
from public.admin_workflow_audit audit
join public.organizer_experience_evidence evidence on evidence.id = audit.target_id
where audit.workflow = 'ORGANIZER' and audit.action = 'EXPERIENCE_EVIDENCE_REVIEWED'
on conflict (source_audit_id) do nothing;

create or replace function public.record_organizer_evidence_review_history()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_application_user_id uuid;
begin
  if new.status is distinct from old.status then
    select user_id into v_application_user_id
    from public.organizer_applications where id = new.application_id;
    insert into public.organizer_application_history (
      application_id, user_id, event, previous_status, new_status, reason, actor_id
    ) values (
      new.application_id, v_application_user_id, 'EXPERIENCE_EVIDENCE_REVIEWED',
      old.status, new.status, new.reviewer_note, new.reviewed_by
    );
  end if;
  return new;
end;
$$;
revoke all on function public.record_organizer_evidence_review_history() from public, anon, authenticated;
drop trigger if exists record_organizer_evidence_review_history on public.organizer_experience_evidence;
create trigger record_organizer_evidence_review_history
  after update of status on public.organizer_experience_evidence
  for each row execute function public.record_organizer_evidence_review_history();

create or replace function public.submit_trip_organizer_application(p_details jsonb)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_application_id uuid;
  v_profile public.profiles%rowtype;
  v_has_experience boolean;
  v_driving_relevant boolean;
  v_experience text;
  v_email text;
begin
  if auth.uid() is null then
    raise exception 'Sign in to apply for Trip Organizer access.' using errcode = '42501';
  end if;
  if jsonb_typeof(p_details) is distinct from 'object'
    or nullif(trim(p_details ->> 'legal_name'), '') is null
    or char_length(trim(p_details ->> 'legal_name')) not between 2 and 160
    or nullif(trim(p_details ->> 'residential_address'), '') is null
    or char_length(trim(p_details ->> 'residential_address')) not between 5 and 1000
    or nullif(trim(p_details ->> 'primary_mobile'), '') is null
    or char_length(trim(p_details ->> 'primary_mobile')) not between 7 and 32
    or (nullif(trim(p_details ->> 'alternate_mobile'), '') is not null
      and char_length(trim(p_details ->> 'alternate_mobile')) not between 7 and 32)
    or jsonb_typeof(p_details -> 'has_previous_experience') is distinct from 'boolean'
    or jsonb_typeof(p_details -> 'driving_relevant') is distinct from 'boolean'
    or jsonb_typeof(p_details -> 'declaration_accepted') is distinct from 'boolean'
    or (p_details ->> 'declaration_accepted')::boolean is distinct from true then
    raise exception 'Organizer application details or declaration are invalid.' using errcode = '22023';
  end if;

  select * into v_profile from public.profiles where id = auth.uid() for update;
  if not found or v_profile.account_status is distinct from 'ACTIVE'
    or v_profile.account_type is distinct from 'USER'
    or v_profile.role not in ('USER', 'TRIP_ORGANIZER')
    or exists (select 1 from public.agency_profiles agency where agency.owner_user_id = auth.uid()) then
    raise exception 'Only an active individual traveler account can apply as a Trip Organizer.' using errcode = '42501';
  end if;
  v_email := lower(trim(coalesce(p_details ->> 'registered_email', '')));
  if v_email = '' or v_email is distinct from lower(trim(coalesce(v_profile.email, ''))) then
    raise exception 'Use the email address registered to this account.' using errcode = '22023';
  end if;

  v_has_experience := (p_details ->> 'has_previous_experience')::boolean;
  v_driving_relevant := (p_details ->> 'driving_relevant')::boolean;
  v_experience := nullif(trim(p_details ->> 'previous_trip_details'), '');
  if v_has_experience and v_experience is not null and char_length(v_experience) > 2000 then
    raise exception 'Previous trip details must be 2,000 characters or fewer.' using errcode = '22023';
  end if;
  if not v_has_experience then v_experience := null; end if;

  insert into public.organizer_applications (
    user_id, applicant_name, contact_email, organization_name, experience, website,
    has_previous_experience, driving_relevant, status, reviewer_note, submitted_at, reviewed_at, reviewed_by
  ) values (
    auth.uid(), trim(p_details ->> 'legal_name'), v_email, null, v_experience, null,
    v_has_experience, v_driving_relevant, 'PENDING', null, now(), null, null
  )
  on conflict (user_id) do update
  set applicant_name = excluded.applicant_name,
      contact_email = excluded.contact_email,
      organization_name = null,
      experience = excluded.experience,
      website = null,
      has_previous_experience = excluded.has_previous_experience,
      driving_relevant = excluded.driving_relevant,
      status = 'PENDING',
      reviewer_note = null,
      submitted_at = now(),
      reviewed_at = null,
      reviewed_by = null
  where public.organizer_applications.status in ('REJECTED', 'NEEDS_INFORMATION')
  returning id into v_application_id;

  if v_application_id is null then
    raise exception 'An organizer application is already pending, approved, or suspended.' using errcode = '23505';
  end if;

  insert into public.organizer_private_details (
    application_id, user_id, legal_name, residential_address, registered_email,
    primary_mobile, alternate_mobile, driving_relevant, driving_verification_status,
    has_previous_experience, previous_trip_details, aadhaar_verification_status,
    pan_verification_status, declaration_at, updated_at
  ) values (
    v_application_id, auth.uid(), trim(p_details ->> 'legal_name'),
    trim(p_details ->> 'residential_address'), v_email, trim(p_details ->> 'primary_mobile'),
    nullif(trim(p_details ->> 'alternate_mobile'), ''), v_driving_relevant,
    case when v_driving_relevant then 'PENDING' else 'NOT_REQUIRED' end,
    v_has_experience, v_experience, 'PENDING', 'PENDING', now(), now()
  )
  on conflict (application_id) do update
  set legal_name = excluded.legal_name,
      residential_address = excluded.residential_address,
      registered_email = excluded.registered_email,
      primary_mobile = excluded.primary_mobile,
      alternate_mobile = excluded.alternate_mobile,
      driving_relevant = excluded.driving_relevant,
      driving_verification_status = case
        when excluded.driving_relevant then 'PENDING' else 'NOT_REQUIRED'
      end,
      has_previous_experience = excluded.has_previous_experience,
      previous_trip_details = excluded.previous_trip_details,
      aadhaar_verification_status = 'PENDING',
      pan_verification_status = 'PENDING',
      aadhaar_provider_reference = null,
      pan_provider_reference = null,
      declaration_at = now(),
      updated_at = now();

  insert into public.organizer_application_history (
    application_id, user_id, event, new_status, reason
  ) values (
    v_application_id, auth.uid(), 'APPLICATION_SUBMITTED', 'PENDING',
    'Applicant submitted an individual Trip Organizer application.'
  );
  return v_application_id;
end;
$$;
revoke all on function public.submit_trip_organizer_application(jsonb) from public, anon;
grant execute on function public.submit_trip_organizer_application(jsonb) to authenticated;
revoke all on function public.submit_organizer_application(text, text, text) from public, anon, authenticated;

create or replace function public.record_organizer_identity_provider_result(
  p_application_id uuid,
  p_aadhaar_status text,
  p_pan_status text,
  p_aadhaar_reference text default null,
  p_pan_reference text default null,
  p_driving_status text default 'PENDING'
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_user_id uuid;
  v_driving_relevant boolean;
  v_has_private_details boolean;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Identity provider results must be recorded by the trusted server integration.' using errcode = '42501';
  end if;
  if p_aadhaar_status is null or p_aadhaar_status not in ('PENDING', 'VERIFIED', 'FAILED')
    or p_pan_status is null
    or p_pan_status not in ('PENDING', 'VERIFIED', 'FAILED')
    or p_driving_status is null
    or p_driving_status not in ('PENDING', 'VERIFIED', 'FAILED', 'NOT_REQUIRED')
    or (p_aadhaar_reference is not null and char_length(p_aadhaar_reference) > 200)
    or (p_pan_reference is not null and char_length(p_pan_reference) > 200) then
    raise exception 'Provider verification result is invalid.' using errcode = '22023';
  end if;
  select application.user_id, coalesce(details.driving_relevant, application.driving_relevant, false),
         details.application_id is not null
  into v_user_id, v_driving_relevant, v_has_private_details
  from public.organizer_applications application
  left join public.organizer_private_details details on details.application_id = application.id
  where application.id = p_application_id for update of application;
  if not found or not v_has_private_details then
    raise exception 'Organizer application not found.' using errcode = 'P0002';
  end if;
  if v_driving_relevant and p_driving_status = 'NOT_REQUIRED' then
    raise exception 'Driving verification cannot be marked not required when driving is relevant.' using errcode = '22023';
  end if;
  update public.organizer_private_details
  set aadhaar_verification_status = p_aadhaar_status,
      pan_verification_status = p_pan_status,
      aadhaar_provider_reference = p_aadhaar_reference,
      pan_provider_reference = p_pan_reference,
      driving_verification_status = case
        when driving_relevant then p_driving_status else 'NOT_REQUIRED'
      end,
      updated_at = now()
  where application_id = p_application_id;
  update public.profiles
  set identity_verified = (p_aadhaar_status = 'VERIFIED' and p_pan_status = 'VERIFIED'),
      updated_at = now()
  where id = v_user_id;
  insert into public.organizer_application_history (
    application_id, user_id, event, reason, metadata
  ) values (
    p_application_id, v_user_id, 'IDENTITY_PROVIDER_RESULT',
    'Authorized verification provider returned status results. No identity number stored.',
    jsonb_build_object(
      'aadhaar_status', p_aadhaar_status,
      'pan_status', p_pan_status,
      'driving_status', case when v_driving_relevant then p_driving_status else 'NOT_REQUIRED' end
    )
  );
end;
$$;
revoke all on function public.record_organizer_identity_provider_result(uuid, text, text, text, text, text) from public, anon, authenticated;
grant execute on function public.record_organizer_identity_provider_result(uuid, text, text, text, text, text) to service_role;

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
  v_application public.organizer_applications%rowtype;
  v_aadhaar_status text;
  v_pan_status text;
  v_driving_relevant boolean;
  v_driving_status text;
  v_note text := nullif(trim(p_note), '');
begin
  if not public.is_platform_admin() then
    raise exception 'Only platform administrators can review organizer applications.' using errcode = '42501';
  end if;
  if p_status is null or p_status not in ('APPROVED', 'REJECTED', 'NEEDS_INFORMATION')
    or (v_note is not null and char_length(v_note) > 1000)
    or (p_status in ('REJECTED', 'NEEDS_INFORMATION') and char_length(coalesce(v_note, '')) < 3) then
    raise exception 'Organizer review decision and reason are invalid.' using errcode = '22023';
  end if;
  select * into v_application from public.organizer_applications
    where id = p_application_id for update;
  if not found or v_application.status <> 'PENDING' or v_application.user_id = auth.uid() then
    raise exception 'Application is not pending or cannot be reviewed by this administrator.' using errcode = '42501';
  end if;
  if exists (select 1 from public.agency_profiles agency where agency.owner_user_id = v_application.user_id) then
    raise exception 'Agency applications must be reviewed separately.' using errcode = '42501';
  end if;
  if p_status = 'APPROVED' then
    select aadhaar_verification_status, pan_verification_status,
           driving_relevant, driving_verification_status
    into v_aadhaar_status, v_pan_status, v_driving_relevant, v_driving_status
    from public.organizer_private_details
    where application_id = p_application_id;
    if v_aadhaar_status is distinct from 'VERIFIED' or v_pan_status is distinct from 'VERIFIED' then
      raise exception 'Aadhaar and PAN verification must succeed through the authorized provider before organizer approval.' using errcode = '42501';
    end if;
    if v_driving_relevant and v_driving_status is distinct from 'VERIFIED' then
      raise exception 'Driving permit verification must succeed through the authorized provider when driving is relevant.' using errcode = '42501';
    end if;
  end if;

  update public.organizer_applications
  set status = p_status, reviewer_note = v_note, reviewed_at = now(), reviewed_by = auth.uid()
  where id = p_application_id;
  if p_status = 'APPROVED' then
    update public.profiles
    set role = 'TRIP_ORGANIZER', account_classification = 'trip_organizer', updated_at = now()
    where id = v_application.user_id and role in ('USER', 'TRIP_ORGANIZER');
    if not found then
      raise exception 'Only individual traveler accounts can receive Trip Organizer access.' using errcode = '42501';
    end if;
  end if;
  insert into public.admin_review_audit (
    review_type, subject_id, actor_id, previous_status, new_status, reviewer_note
  ) values ('ORGANIZER', p_application_id, auth.uid(), v_application.status, p_status, v_note);
  insert into public.organizer_application_history (
    application_id, user_id, event, previous_status, new_status, reason, actor_id
  ) values (
    p_application_id, v_application.user_id, 'STATUS_CHANGED',
    v_application.status, p_status, v_note, auth.uid()
  );
end;
$$;
revoke all on function public.review_organizer_application(uuid, text, text) from public, anon;
grant execute on function public.review_organizer_application(uuid, text, text) to authenticated;

create or replace function public.admin_set_organizer_status(
  p_application_id uuid, p_action text, p_reason text
)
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
  if p_action is null or p_action not in ('SUSPEND', 'REINSTATE')
    or char_length(trim(coalesce(p_reason, ''))) not between 3 and 1000 then
    raise exception 'A valid organizer action and reason are required.' using errcode = '22023';
  end if;
  select * into v_application from public.organizer_applications
    where id = p_application_id for update;
  if not found or v_application.user_id = auth.uid()
    or exists (select 1 from public.agency_profiles agency where agency.owner_user_id = v_application.user_id) then
    raise exception 'Individual organizer application not found or self-management is not permitted.' using errcode = '42501';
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
  set role = case when p_action = 'SUSPEND' then 'USER' else 'TRIP_ORGANIZER' end,
      account_classification = case when p_action = 'SUSPEND' then 'traveler' else 'trip_organizer' end,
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
  insert into public.organizer_application_history (
    application_id, user_id, event, previous_status, new_status, reason, actor_id
  ) values (
    p_application_id, v_application.user_id,
    case when p_action = 'SUSPEND' then 'ORGANIZER_SUSPENDED' else 'ORGANIZER_REINSTATED' end,
    v_application.status, v_new_status, trim(p_reason), auth.uid()
  );
end;
$$;
revoke all on function public.admin_set_organizer_status(uuid, text, text) from public, anon;
grant execute on function public.admin_set_organizer_status(uuid, text, text) to authenticated;

drop policy if exists "Public organizer trust scores are readable" on public.organizer_trust_scores;
create policy "Public organizer trust scores are readable"
  on public.organizer_trust_scores for select to authenticated
  using (organizer_verified or public.is_platform_admin());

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
      and profile.role = 'TRIP_ORGANIZER'
      and profile.account_classification = 'trip_organizer'
      and profile.account_type = 'USER'
      and profile.account_status = 'ACTIVE'
      and application.status = 'APPROVED'
      and not exists (
        select 1 from public.agency_profiles agency where agency.owner_user_id = profile.id
      )
  );
$$;
revoke all on function public.can_publish_individual(uuid) from public, anon;
grant execute on function public.can_publish_individual(uuid) to authenticated;

create table if not exists public.organizer_trust_score_history (
  id uuid primary key default gen_random_uuid(),
  organizer_id uuid not null references public.profiles(id) on delete cascade,
  score integer not null check (score between 0 and 100),
  formula_version integer not null,
  identity_verified boolean not null,
  organizer_verified boolean not null,
  reviewed_previous_experience boolean not null,
  completed_trips integer not null,
  participant_review_count integer not null,
  community_rating numeric(3,2),
  trip_completion_rate numeric(5,4),
  confirmed_policy_violations integer not null,
  policy_violation_penalty integer not null,
  rationale text not null,
  recorded_at timestamptz not null default now()
);
create index if not exists organizer_trust_score_history_latest_idx
  on public.organizer_trust_score_history(organizer_id, recorded_at desc);
alter table public.organizer_trust_score_history enable row level security;
revoke all on public.organizer_trust_score_history from public, anon, authenticated;
grant select on public.organizer_trust_score_history to authenticated;
drop policy if exists "Admins can read organizer trust score history" on public.organizer_trust_score_history;
create policy "Admins can read organizer trust score history"
  on public.organizer_trust_score_history for select to authenticated
  using (public.is_platform_admin());

create or replace function public.refresh_organizer_trust_score(p_organizer_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_identity_verified boolean := false;
  v_organizer_verified boolean := false;
  v_previous_experience_verified boolean := false;
  v_completed_trips integer := 0;
  v_total_completed_window integer := 0;
  v_review_count integer := 0;
  v_confirmed_violations integer := 0;
  v_violation_penalty integer := 0;
  v_average_rating numeric(3,2);
  v_completion_rate numeric(5,4);
  v_score integer;
begin
  select coalesce(private_details.aadhaar_verification_status = 'VERIFIED'
                    and private_details.pan_verification_status = 'VERIFIED', false),
         coalesce(profile.role = 'TRIP_ORGANIZER'
                    and profile.account_classification = 'trip_organizer'
                    and application.status = 'APPROVED', false),
         coalesce(application.previous_experience_verified, false)
  into v_identity_verified, v_organizer_verified, v_previous_experience_verified
  from public.profiles profile
  left join public.organizer_applications application on application.user_id = profile.id
  left join public.organizer_private_details private_details on private_details.application_id = application.id
  where profile.id = p_organizer_id;

  if not found or not v_organizer_verified then
    delete from public.organizer_trust_scores where organizer_id = p_organizer_id;
    update public.profiles set trust_score = 0, trust_score_version = 2
      where id = p_organizer_id;
    return;
  end if;

  select count(*) filter (where trip.status = 'ARCHIVED')::integer,
         count(*)::integer
  into v_completed_trips, v_total_completed_window
  from public.trips trip
  where trip.created_by = p_organizer_id
    and trip.publisher_agency_id is null
    and trip.visibility = 'PUBLIC'
    and trip.status in ('OPEN', 'FULL', 'ARCHIVED')
    and trip.end_date < current_date;

  select count(*)::integer, round(avg(review.rating)::numeric, 2)
  into v_review_count, v_average_rating
  from public.trip_reviews review
  where review.subject_user_id = p_organizer_id
    and review.status = 'ACTIVE';

  select count(*)::integer into v_confirmed_violations
  from public.abuse_reports report
  left join public.trips trip on trip.id = report.trip_id
  where report.status = 'ACTIONED'
    and (report.reported_user_id = p_organizer_id
      or (report.reported_user_id is null and trip.created_by = p_organizer_id));

  v_violation_penalty := least(v_confirmed_violations * 10, 30);
  if v_total_completed_window > 0 then
    v_completion_rate := v_completed_trips::numeric / v_total_completed_window;
  end if;

  v_score := greatest(0,
    (case when v_identity_verified then 20 else 0 end)
    + 20
    + (case when v_previous_experience_verified then 10 else 0 end)
    + least(v_completed_trips * 4, 20)
    + (case when v_review_count > 0 then
        round(15 * (v_average_rating / 5) * least(v_review_count::numeric / 5, 1))::integer
       else 0 end)
    + (case when v_completion_rate is not null then round(15 * v_completion_rate)::integer else 0 end)
    - v_violation_penalty
  );

  insert into public.organizer_trust_scores (
    organizer_id, score, formula_version, identity_verified, organizer_verified,
    reviewed_previous_experience, completed_trips, participant_review_count,
    community_rating, trip_completion_rate, updated_at
  ) values (
    p_organizer_id, least(v_score, 100), 2, v_identity_verified, true,
    v_previous_experience_verified, v_completed_trips, v_review_count,
    v_average_rating, v_completion_rate, now()
  )
  on conflict (organizer_id) do update set
    score = excluded.score,
    formula_version = excluded.formula_version,
    identity_verified = excluded.identity_verified,
    organizer_verified = excluded.organizer_verified,
    reviewed_previous_experience = excluded.reviewed_previous_experience,
    completed_trips = excluded.completed_trips,
    participant_review_count = excluded.participant_review_count,
    community_rating = excluded.community_rating,
    trip_completion_rate = excluded.trip_completion_rate,
    updated_at = now();

  if not exists (
    select 1 from public.organizer_trust_score_history history
    where history.organizer_id = p_organizer_id
      and history.score = least(v_score, 100)
      and history.formula_version = 2
      and history.identity_verified = v_identity_verified
      and history.organizer_verified = true
      and history.reviewed_previous_experience = v_previous_experience_verified
      and history.completed_trips = v_completed_trips
      and history.participant_review_count = v_review_count
      and history.community_rating is not distinct from v_average_rating
      and history.trip_completion_rate is not distinct from v_completion_rate
      and history.confirmed_policy_violations = v_confirmed_violations
      and history.policy_violation_penalty = v_violation_penalty
    order by history.recorded_at desc
    limit 1
  ) then
    insert into public.organizer_trust_score_history (
      organizer_id, score, formula_version, identity_verified, organizer_verified,
      reviewed_previous_experience, completed_trips, participant_review_count,
      community_rating, trip_completion_rate, confirmed_policy_violations,
      policy_violation_penalty, rationale
    ) values (
      p_organizer_id, least(v_score, 100), 2, v_identity_verified, true,
      v_previous_experience_verified, v_completed_trips, v_review_count,
      v_average_rating, v_completion_rate, v_confirmed_violations,
      v_violation_penalty,
      'System-calculated from provider verification, approved organizer status, verified experience, completed trips, active participant reviews, completion rate, and confirmed actioned policy reports.'
    );
  end if;

  update public.profiles
  set trust_score = least(v_score, 100), trust_score_version = 2
  where id = p_organizer_id;
end;
$$;
revoke all on function public.refresh_organizer_trust_score(uuid) from public, anon, authenticated;

create or replace function public.refresh_organizer_trust_score_trigger()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if tg_table_name = 'profiles' then
    perform public.refresh_organizer_trust_score(new.id);
  elsif tg_table_name = 'organizer_applications' then
    perform public.refresh_organizer_trust_score(new.user_id);
  elsif tg_table_name = 'organizer_private_details' then
    perform public.refresh_organizer_trust_score(new.user_id);
  elsif tg_table_name = 'abuse_reports' then
    if tg_op <> 'INSERT' and old.reported_user_id is not null then
      perform public.refresh_organizer_trust_score(old.reported_user_id);
    end if;
    if tg_op <> 'DELETE' then
      if new.reported_user_id is not null then
        perform public.refresh_organizer_trust_score(new.reported_user_id);
      elsif new.trip_id is not null then
        perform public.refresh_organizer_trust_score((select created_by from public.trips where id = new.trip_id));
      end if;
    end if;
  elsif tg_table_name = 'trips' then
    if tg_op = 'DELETE' then
      perform public.refresh_organizer_trust_score(old.created_by);
    else
      perform public.refresh_organizer_trust_score(new.created_by);
      if tg_op = 'UPDATE' and old.created_by is distinct from new.created_by then
        perform public.refresh_organizer_trust_score(old.created_by);
      end if;
    end if;
  elsif tg_table_name = 'trip_reviews' then
    if tg_op <> 'INSERT' and old.subject_user_id is not null then
      perform public.refresh_organizer_trust_score(old.subject_user_id);
    end if;
    if tg_op <> 'DELETE' and new.subject_user_id is not null then
      perform public.refresh_organizer_trust_score(new.subject_user_id);
    end if;
  end if;
  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$$;
revoke all on function public.refresh_organizer_trust_score_trigger() from public, anon, authenticated;

drop trigger if exists refresh_organizer_trust_on_private_details on public.organizer_private_details;
create trigger refresh_organizer_trust_on_private_details
  after insert or update on public.organizer_private_details
  for each row execute function public.refresh_organizer_trust_score_trigger();
drop trigger if exists refresh_organizer_trust_on_abuse_report on public.abuse_reports;
create trigger refresh_organizer_trust_on_abuse_report
  after insert or update or delete on public.abuse_reports
  for each row execute function public.refresh_organizer_trust_score_trigger();

do $$
declare
  organizer record;
begin
  for organizer in select id from public.profiles where role = 'TRIP_ORGANIZER'
  loop
    perform public.refresh_organizer_trust_score(organizer.id);
  end loop;
end;
$$;

create or replace function public.review_identity_verification(
  p_submission_id uuid, p_status text, p_note text default null
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  raise exception 'Manual identity review is disabled. Configure an authorized provider integration before processing identity verification.'
    using errcode = '0A000';
end;
$$;
revoke all on function public.review_identity_verification(uuid, text, text) from public, anon, authenticated;
update public.profiles profile
set identity_verified = false, updated_at = now()
where profile.identity_verified = true
  and exists (
    select 1 from public.identity_verifications verification
    where verification.user_id = profile.id and verification.status = 'APPROVED'
  );

-- Stop new direct consumer uploads to the legacy manual-Aadhaar workflow.
-- Existing records and private objects remain intact for audit/history.
revoke all on public.identity_verifications from public, anon, authenticated;
grant select (user_id, status, submitted_at, reviewer_note) on public.identity_verifications to authenticated;
drop policy if exists "Users can read their own identity verification" on public.identity_verifications;
create policy "Users can read their own identity verification"
  on public.identity_verifications for select to authenticated
  using (user_id = auth.uid());
drop policy if exists "Admins can review identity verifications" on public.identity_verifications;
revoke insert, update on public.identity_verifications from authenticated;
drop policy if exists "Users can submit their own identity verification" on public.identity_verifications;
drop policy if exists "Users can update their own pending identity verification" on public.identity_verifications;
drop policy if exists "Users can upload their own verification files" on storage.objects;
drop policy if exists "Users can replace their own verification files" on storage.objects;
drop policy if exists "Admins can review verification files" on storage.objects;

