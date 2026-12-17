-- Version 1 trust scoring and moderated participant reviews.
alter table public.organizer_applications
  add column if not exists previous_experience_verified boolean not null default false;

create table if not exists public.organizer_experience_evidence (
  id uuid primary key default gen_random_uuid(),
  application_id uuid not null references public.organizer_applications(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  storage_path text not null unique,
  file_name text not null check (char_length(file_name) between 1 and 200),
  mime_type text not null check (mime_type in ('application/pdf', 'image/jpeg', 'image/png', 'image/webp')),
  status text not null default 'PENDING' check (status in ('PENDING', 'VERIFIED', 'REJECTED')),
  reviewer_note text,
  reviewed_by uuid references public.profiles(id),
  reviewed_at timestamptz,
  created_at timestamptz not null default now(),
  check (storage_path like user_id::text || '/' || application_id::text || '/%')
);
create index if not exists organizer_experience_evidence_application_idx
  on public.organizer_experience_evidence(application_id, created_at);
alter table public.organizer_experience_evidence enable row level security;
revoke all on public.organizer_experience_evidence from public, anon, authenticated;
grant select, insert on public.organizer_experience_evidence to authenticated;
drop policy if exists "Applicants and admins can read experience evidence metadata" on public.organizer_experience_evidence;
create policy "Applicants and admins can read experience evidence metadata"
  on public.organizer_experience_evidence for select to authenticated
  using (user_id = auth.uid() or public.is_platform_admin());
drop policy if exists "Applicants can register their own experience evidence" on public.organizer_experience_evidence;
create policy "Applicants can register their own experience evidence"
  on public.organizer_experience_evidence for insert to authenticated
  with check (
    user_id = auth.uid()
    and status = 'PENDING'
    and exists (
      select 1 from public.organizer_applications application
      where application.id = application_id and application.user_id = auth.uid()
    )
  );

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('organizer-experience-evidence', 'organizer-experience-evidence', false, 10485760,
        array['application/pdf', 'image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do update
set public = false,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;
drop policy if exists "Applicants can upload private organizer evidence" on storage.objects;
create policy "Applicants can upload private organizer evidence" on storage.objects
  for insert to authenticated
  with check (
    bucket_id = 'organizer-experience-evidence'
    and (storage.foldername(name))[1] = auth.uid()::text
    and exists (
      select 1 from public.organizer_applications application
      where application.id::text = (storage.foldername(name))[2]
        and application.user_id = auth.uid()
    )
  );
drop policy if exists "Applicants can clean up their private organizer evidence" on storage.objects;
create policy "Applicants can clean up their private organizer evidence" on storage.objects
  for delete to authenticated
  using (
    bucket_id = 'organizer-experience-evidence'
    and (storage.foldername(name))[1] = auth.uid()::text
  );
drop policy if exists "Applicants and admins can read private organizer evidence" on storage.objects;
create policy "Applicants and admins can read private organizer evidence" on storage.objects
  for select to authenticated
  using (
    bucket_id = 'organizer-experience-evidence'
    and (
      (storage.foldername(name))[1] = auth.uid()::text
      or public.is_platform_admin()
    )
  );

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
  v_average_rating numeric(3,2);
  v_completion_rate numeric(5,4);
  v_score integer;
begin
  select coalesce(profile.identity_verified, false),
         coalesce(profile.role = 'TRAVEL_AGENT' and application.status = 'APPROVED', false),
         coalesce(application.previous_experience_verified, false)
  into v_identity_verified, v_organizer_verified, v_previous_experience_verified
  from public.profiles profile
  left join public.organizer_applications application on application.user_id = profile.id
  where profile.id = p_organizer_id;

  if not found or not v_organizer_verified then
    delete from public.organizer_trust_scores where organizer_id = p_organizer_id;
    update public.profiles set trust_score = 0, trust_score_version = 1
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

  if v_total_completed_window > 0 then
    v_completion_rate := v_completed_trips::numeric / v_total_completed_window;
  end if;

  v_score :=
    (case when v_identity_verified then 20 else 0 end)
    + 20
    + (case when v_previous_experience_verified then 10 else 0 end)
    + least(v_completed_trips * 4, 20)
    + (case when v_review_count > 0 then
        round(15 * (v_average_rating / 5) * least(v_review_count::numeric / 5, 1))::integer
       else 0 end)
    + (case when v_completion_rate is not null then round(15 * v_completion_rate)::integer else 0 end);

  insert into public.organizer_trust_scores (
    organizer_id, score, formula_version, identity_verified, organizer_verified,
    reviewed_previous_experience, completed_trips, participant_review_count,
    community_rating, trip_completion_rate, updated_at
  ) values (
    p_organizer_id, least(v_score, 100), 1, v_identity_verified, true,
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

  update public.profiles
  set trust_score = least(v_score, 100), trust_score_version = 1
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

drop trigger if exists refresh_organizer_trust_on_profile_insert on public.profiles;
create trigger refresh_organizer_trust_on_profile_insert
  after insert on public.profiles
  for each row execute function public.refresh_organizer_trust_score_trigger();
drop trigger if exists refresh_organizer_trust_on_profile_change on public.profiles;
create trigger refresh_organizer_trust_on_profile_change
  after update of role, identity_verified on public.profiles
  for each row execute function public.refresh_organizer_trust_score_trigger();
drop trigger if exists refresh_organizer_trust_on_application_change on public.organizer_applications;
create trigger refresh_organizer_trust_on_application_change
  after insert or update on public.organizer_applications
  for each row execute function public.refresh_organizer_trust_score_trigger();
drop trigger if exists refresh_organizer_trust_on_trip_change on public.trips;
create trigger refresh_organizer_trust_on_trip_change
  after insert or update or delete on public.trips
  for each row execute function public.refresh_organizer_trust_score_trigger();
drop trigger if exists refresh_organizer_trust_on_review_change on public.trip_reviews;
create trigger refresh_organizer_trust_on_review_change
  after insert or update or delete on public.trip_reviews
  for each row execute function public.refresh_organizer_trust_score_trigger();

do $$
declare
  organizer record;
begin
  for organizer in select id from public.profiles where role = 'TRAVEL_AGENT'
  loop
    perform public.refresh_organizer_trust_score(organizer.id);
  end loop;
end;
$$;

drop policy if exists "Admins can read review reports" on public.review_reports;
create policy "Admins can read review reports"
  on public.review_reports for select to authenticated
  using (public.is_platform_admin());
drop policy if exists "Admins can read all reviews" on public.trip_reviews;
create policy "Admins can read all reviews"
  on public.trip_reviews for select to authenticated
  using (public.is_platform_admin());
revoke insert, update on public.trip_reviews from authenticated;

create or replace function public.submit_trip_review(
  p_trip_id uuid,
  p_subject_user_id uuid default null,
  p_subject_agency_id uuid default null,
  p_rating integer default null,
  p_review text default null,
  p_category_ratings jsonb default '{}'::jsonb
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_review_id uuid;
  v_created_at timestamptz;
  v_trip_creator uuid;
  v_trip_agency uuid;
begin
  if auth.uid() is null then raise exception 'Sign in to submit a review.' using errcode = '42501'; end if;
  if p_rating is null or p_rating not between 1 and 5
    or char_length(trim(coalesce(p_review, ''))) not between 10 and 3000
    or jsonb_typeof(coalesce(p_category_ratings, '{}'::jsonb)) <> 'object'
    or ((case when p_subject_user_id is not null then 1 else 0 end
         + case when p_subject_agency_id is not null then 1 else 0 end) <> 1) then
    raise exception 'Review details are invalid.' using errcode = '22023';
  end if;

  select trip.created_by, trip.publisher_agency_id
  into v_trip_creator, v_trip_agency
  from public.trips trip
  where trip.id = p_trip_id
    and trip.status = 'ARCHIVED'
    and trip.end_date < current_date;
  if not found then raise exception 'Reviews require a completed trip.' using errcode = 'P0002'; end if;
  if not exists (
    select 1 from public.trip_members member
    where member.trip_id = p_trip_id
      and member.user_id = auth.uid()
      and member.status = 'APPROVED'
  ) then
    raise exception 'Only confirmed trip participants can submit reviews.' using errcode = '42501';
  end if;
  if p_subject_user_id is not null
    and (p_subject_user_id = auth.uid() or p_subject_user_id <> v_trip_creator) then
    raise exception 'The selected organizer did not lead this trip.' using errcode = '42501';
  end if;
  if p_subject_agency_id is not null
    and (p_subject_agency_id <> v_trip_agency or public.is_agency_representative(p_subject_agency_id)) then
    raise exception 'This account cannot review the selected agency for this trip.' using errcode = '42501';
  end if;

  select review.id, review.created_at
  into v_review_id, v_created_at
  from public.trip_reviews review
  where review.trip_id = p_trip_id
    and review.participant_id = auth.uid()
    and review.subject_user_id is not distinct from p_subject_user_id
    and review.subject_agency_id is not distinct from p_subject_agency_id
  for update;

  if found then
    if now() > v_created_at + interval '30 days' then
      raise exception 'Reviews can only be edited for 30 days after submission.' using errcode = '42501';
    end if;
    update public.trip_reviews
    set rating = p_rating,
        review = trim(p_review),
        category_ratings = coalesce(p_category_ratings, '{}'::jsonb),
        updated_at = now()
    where id = v_review_id;
  else
    insert into public.trip_reviews (
      trip_id, participant_id, subject_user_id, subject_agency_id, rating, review, category_ratings
    ) values (
      p_trip_id, auth.uid(), p_subject_user_id, p_subject_agency_id,
      p_rating, trim(p_review), coalesce(p_category_ratings, '{}'::jsonb)
    )
    returning id into v_review_id;
  end if;
  return v_review_id;
end;
$$;
revoke all on function public.submit_trip_review(uuid, uuid, uuid, integer, text, jsonb) from public, anon;
grant execute on function public.submit_trip_review(uuid, uuid, uuid, integer, text, jsonb) to authenticated;

create or replace function public.admin_review_organizer_experience_evidence(
  p_evidence_id uuid,
  p_status text,
  p_reason text
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_user_id uuid;
  v_application_id uuid;
  v_previous_status text;
  v_previous_verified boolean;
  v_verified boolean;
begin
  if not public.is_platform_admin() then
    raise exception 'Only platform administrators can review experience evidence.' using errcode = '42501';
  end if;
  if p_status is null or p_status not in ('VERIFIED', 'REJECTED')
    or char_length(trim(coalesce(p_reason, ''))) not between 3 and 1000 then
    raise exception 'A verification decision and reason are required.' using errcode = '22023';
  end if;
  select evidence.user_id, evidence.application_id, evidence.status
  into v_user_id, v_application_id, v_previous_status
  from public.organizer_experience_evidence evidence
  where evidence.id = p_evidence_id
  for update;
  if not found or v_user_id = auth.uid() then
    raise exception 'Evidence was not found or cannot be reviewed by this administrator.' using errcode = '42501';
  end if;
  update public.organizer_experience_evidence
  set status = p_status, reviewer_note = trim(p_reason), reviewed_by = auth.uid(), reviewed_at = now()
  where id = p_evidence_id;
  select exists (
    select 1 from public.organizer_experience_evidence
    where application_id = v_application_id and status = 'VERIFIED'
  ) into v_verified;
  select previous_experience_verified into v_previous_verified
  from public.organizer_applications where id = v_application_id;
  update public.organizer_applications
  set previous_experience_verified = v_verified
  where id = v_application_id;
  insert into public.admin_workflow_audit (
    actor_id, workflow, action, target_id, reason, previous_value, new_value
  ) values (
    auth.uid(), 'ORGANIZER', 'EXPERIENCE_EVIDENCE_REVIEWED', p_evidence_id, trim(p_reason),
    jsonb_build_object('status', v_previous_status, 'previous_experience_verified', v_previous_verified),
    jsonb_build_object('status', p_status, 'previous_experience_verified', v_verified, 'application_id', v_application_id)
  );
end;
$$;
revoke all on function public.admin_review_organizer_experience_evidence(uuid, text, text) from public, anon;
grant execute on function public.admin_review_organizer_experience_evidence(uuid, text, text) to authenticated;

drop function if exists public.admin_moderate_trip_review(uuid, text, text);
create function public.admin_moderate_trip_review(
  p_report_id uuid,
  p_decision text,
  p_reason text
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_previous_status text;
  v_report_status text;
  v_review_id uuid;
  v_trip_id uuid;
begin
  if not public.is_platform_admin() then
    raise exception 'Only platform administrators can moderate reviews.' using errcode = '42501';
  end if;
  if p_decision is null or p_decision not in ('DISMISS', 'HIDE', 'REMOVE')
    or char_length(trim(coalesce(p_reason, ''))) not between 3 and 1000 then
    raise exception 'Moderation decision and reason are required.' using errcode = '22023';
  end if;
  select report.status, report.review_id
  into v_report_status, v_review_id
  from public.review_reports report
  where report.id = p_report_id
  for update;
  if not found then raise exception 'Review report not found.' using errcode = 'P0002'; end if;
  if v_report_status <> 'PENDING' then
    raise exception 'This review report has already been resolved.' using errcode = '55000';
  end if;
  select review.status, review.trip_id
  into v_previous_status, v_trip_id
  from public.trip_reviews review
  where review.id = v_review_id
  for update;
  if not found then raise exception 'Reported review not found.' using errcode = 'P0002'; end if;
  if p_decision = 'HIDE' then
    update public.trip_reviews set status = 'HIDDEN', updated_at = now() where id = v_review_id;
  elsif p_decision = 'REMOVE' then
    update public.trip_reviews set status = 'REMOVED', updated_at = now() where id = v_review_id;
  end if;
  update public.review_reports
  set status = case when p_decision = 'DISMISS' then 'DISMISSED' else 'RESOLVED' end,
      reviewer_note = trim(p_reason),
      reviewed_by = auth.uid(),
      reviewed_at = now()
  where id = p_report_id;
  insert into public.admin_workflow_audit (
    actor_id, workflow, action, target_id, reason, previous_value, new_value
  ) values (
    auth.uid(), 'ABUSE', 'REVIEW_MODERATED', p_report_id, trim(p_reason),
    jsonb_build_object('report_status', v_report_status, 'review_status', v_previous_status, 'review_id', v_review_id, 'trip_id', v_trip_id),
    jsonb_build_object('decision', p_decision, 'report_status', case when p_decision = 'DISMISS' then 'DISMISSED' else 'RESOLVED' end,
      'review_status', case when p_decision = 'HIDE' then 'HIDDEN' when p_decision = 'REMOVE' then 'REMOVED' else v_previous_status end)
  );
end;
$$;
revoke all on function public.admin_moderate_trip_review(uuid, text, text) from public, anon;
grant execute on function public.admin_moderate_trip_review(uuid, text, text) to authenticated;
