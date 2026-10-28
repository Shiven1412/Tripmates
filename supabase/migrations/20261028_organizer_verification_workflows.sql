-- Applied after the privilege-hardening migration.
alter table public.identity_verifications
  add column if not exists reviewed_by uuid references public.profiles(id);

create or replace function public.prevent_identity_review_field_changes()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if tg_op = 'INSERT' and auth.uid() = new.user_id then
    new.reviewer_note := null;
    new.reviewed_at := null;
    new.reviewed_by := null;
    new.submitted_at := now();
  elsif tg_op = 'UPDATE' and auth.uid() = old.user_id then
    if new.user_id is distinct from old.user_id
      or new.status is distinct from 'PENDING'
      or (new.reviewer_note is distinct from old.reviewer_note and new.reviewer_note is not null)
      or (new.reviewed_at is distinct from old.reviewed_at and new.reviewed_at is not null)
      or (new.reviewed_by is distinct from old.reviewed_by and new.reviewed_by is not null) then
      raise exception 'Only an authorized reviewer can change verification decisions or review notes.'
        using errcode = '42501';
    end if;
    new.submitted_at := now();
  end if;

  return new;
end;
$$;

create table if not exists public.organizer_applications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null unique references public.profiles(id) on delete cascade,
  applicant_name text not null,
  contact_email text not null,
  organization_name text not null check (char_length(trim(organization_name)) between 2 and 160),
  experience text not null check (char_length(trim(experience)) between 50 and 2000),
  website text check (website is null or (char_length(website) <= 2048 and website ~* '^https?://')),
  status text not null default 'PENDING' check (status in ('PENDING','APPROVED','REJECTED')),
  reviewer_note text check (reviewer_note is null or char_length(reviewer_note) <= 500),
  submitted_at timestamptz not null default now(),
  reviewed_at timestamptz,
  reviewed_by uuid references public.profiles(id)
);
alter table public.organizer_applications add column if not exists applicant_name text;
alter table public.organizer_applications add column if not exists contact_email text;
update public.organizer_applications a
set applicant_name = coalesce(nullif(a.applicant_name, ''), p.full_name),
    contact_email = coalesce(nullif(a.contact_email, ''), p.email)
from public.profiles p
where p.id = a.user_id
  and (a.applicant_name is null or a.contact_email is null);
alter table public.organizer_applications alter column applicant_name set not null;
alter table public.organizer_applications alter column contact_email set not null;

create index if not exists organizer_applications_status_submitted_idx
  on public.organizer_applications(status, submitted_at asc);
alter table public.organizer_applications enable row level security;
revoke all on public.organizer_applications from anon, authenticated;
grant select on public.organizer_applications to authenticated;
drop policy if exists "Applicants and admins can read organizer applications" on public.organizer_applications;
create policy "Applicants and admins can read organizer applications" on public.organizer_applications
  for select to authenticated using (user_id = auth.uid() or public.is_platform_admin());

create table if not exists public.admin_review_audit (
  id uuid primary key default gen_random_uuid(),
  review_type text not null check (review_type in ('IDENTITY','ORGANIZER')),
  subject_id uuid not null,
  actor_id uuid not null references public.profiles(id),
  previous_status text not null,
  new_status text not null,
  reviewer_note text,
  created_at timestamptz not null default now()
);
create index if not exists admin_review_audit_created_idx
  on public.admin_review_audit(created_at desc);
alter table public.admin_review_audit enable row level security;
revoke all on public.admin_review_audit from anon, authenticated;
grant select on public.admin_review_audit to authenticated;
drop policy if exists "Admins can read review audit" on public.admin_review_audit;
create policy "Admins can read review audit" on public.admin_review_audit
  for select to authenticated using (public.is_platform_admin());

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

  select role, full_name, email into applicant_role, applicant_name, applicant_email
  from public.profiles where id = auth.uid();
  if not found then
    raise exception 'Complete your profile before applying.' using errcode = '23503';
  end if;
  if applicant_role <> 'USER' then
    raise exception 'This account is not eligible to apply for organizer access.' using errcode = '42501';
  end if;

  insert into public.organizer_applications (
    user_id, applicant_name, contact_email, organization_name, experience, website, status, reviewer_note,
    submitted_at, reviewed_at, reviewed_by
  ) values (
    auth.uid(), applicant_name, applicant_email, trim(p_organization_name), trim(p_experience), normalized_website, 'PENDING', null,
    now(), null, null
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
  where public.organizer_applications.status = 'REJECTED'
  returning id into application_id;

  if application_id is null then
    raise exception 'An organizer application is already pending or approved.' using errcode = '23505';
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
  if p_status is null or p_status not in ('APPROVED','REJECTED')
    or (normalized_note is not null and char_length(normalized_note) > 500)
    or (p_status = 'REJECTED' and char_length(coalesce(normalized_note, '')) < 3) then
    raise exception 'Organizer review decision is invalid.' using errcode = '22023';
  end if;

  select user_id, status into application_user_id, previous_status
  from public.organizer_applications where id = p_application_id for update;
  if not found or previous_status <> 'PENDING' then
    raise exception 'This organizer application is no longer pending.' using errcode = 'P0002';
  end if;

  update public.organizer_applications
  set status = p_status, reviewer_note = normalized_note, reviewed_at = now(), reviewed_by = auth.uid()
  where id = p_application_id;

  update public.profiles
  set role = case when p_status = 'APPROVED' and role = 'USER' then 'TRAVEL_AGENT' else role end,
      updated_at = now()
  where id = application_user_id;

  insert into public.admin_review_audit (
    review_type, subject_id, actor_id, previous_status, new_status, reviewer_note
  ) values (
    'ORGANIZER', p_application_id, auth.uid(), previous_status, p_status, normalized_note
  );
end;
$$;
revoke all on function public.review_organizer_application(uuid, text, text) from public, anon;
grant execute on function public.review_organizer_application(uuid, text, text) to authenticated;

create or replace function public.review_identity_verification(
  p_submission_id uuid,
  p_status text,
  p_note text default null
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  previous_status text;
  normalized_note text := nullif(trim(p_note), '');
begin
  if not public.is_platform_admin() then
    raise exception 'Only platform administrators can review identity submissions.' using errcode = '42501';
  end if;
  if p_status is null or p_status not in ('APPROVED','REJECTED')
    or (normalized_note is not null and char_length(normalized_note) > 500)
    or (p_status = 'REJECTED' and char_length(coalesce(normalized_note, '')) < 3) then
    raise exception 'Identity review decision is invalid.' using errcode = '22023';
  end if;

  select status into previous_status
  from public.identity_verifications where id = p_submission_id for update;
  if not found or previous_status <> 'PENDING' then
    raise exception 'This identity submission is no longer pending.' using errcode = 'P0002';
  end if;

  update public.identity_verifications
  set status = p_status, reviewer_note = normalized_note, reviewed_at = now(), reviewed_by = auth.uid()
  where id = p_submission_id;

  insert into public.admin_review_audit (
    review_type, subject_id, actor_id, previous_status, new_status, reviewer_note
  ) values (
    'IDENTITY', p_submission_id, auth.uid(), previous_status, p_status, normalized_note
  );
end;
$$;
revoke all on function public.review_identity_verification(uuid, text, text) from public, anon;
grant execute on function public.review_identity_verification(uuid, text, text) to authenticated;

drop policy if exists "Admins can review identity verifications" on public.identity_verifications;
drop policy if exists "Users can update their own pending identity verification" on public.identity_verifications;
create policy "Users can update their own pending identity verification" on public.identity_verifications
  for update to authenticated using (user_id = auth.uid() and status in ('PENDING','REJECTED'))
  with check (user_id = auth.uid() and status = 'PENDING');

drop policy if exists "Admins can review verification files" on storage.objects;
create policy "Admins can review verification files" on storage.objects
  for select to authenticated
  using (bucket_id = 'identity-verification' and public.is_platform_admin());
