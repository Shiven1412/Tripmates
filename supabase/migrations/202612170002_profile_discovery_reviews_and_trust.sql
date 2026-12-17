-- Incremental beta profile and trust support. No existing data or migrations are rewritten.
alter table public.profiles
  add column if not exists account_type text not null default 'USER'
  check (account_type in ('USER', 'AGENCY')),
  add column if not exists travel_prompts jsonb not null default '{}'::jsonb,
  add column if not exists trust_score integer not null default 0
  check (trust_score between 0 and 100),
  add column if not exists trust_score_version integer not null default 1;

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
    new.account_type := coalesce(new.account_type, 'USER');
    new.trust_score := 0;
    new.trust_score_version := 1;
  elsif tg_op = 'UPDATE' and auth.uid() = old.id then
    if new.role is distinct from old.role
      or new.identity_verified is distinct from old.identity_verified
      or new.upi_verified is distinct from old.upi_verified
      or new.account_status is distinct from old.account_status
      or new.account_type is distinct from old.account_type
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
  before insert or update of role, identity_verified, upi_verified, account_status, account_type, trust_score, trust_score_version
  on public.profiles
  for each row execute function public.prevent_profile_privilege_changes();

create or replace view public.public_profiles with (security_barrier = true) as
select p.id, p.full_name, p.age, p.avatar_url, p.city, p.bio, p.travel_personality,
       p.interests, p.budget, p.group_preference, p.lifestyle, p.identity_verified,
       p.account_type, p.role, p.travel_prompts
from public.profiles p
where p.profile_visibility = 'PUBLIC'
  and p.account_status = 'ACTIVE';
grant select on public.public_profiles to authenticated;

create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.profiles (
    id, full_name, email, role, onboarding_complete, account_type,
    avatar_url, city, bio, travel_personality, interests, budget,
    group_preference, lifestyle, profile_visibility, identity_verified
  ) values (
    new.id,
    coalesce(new.raw_user_meta_data->>'full_name', new.raw_user_meta_data->>'name', split_part(new.email, '@', 1)),
    coalesce(new.email, ''),
    'USER',
    false,
    case when new.raw_user_meta_data->>'account_type' = 'AGENCY' then 'AGENCY' else 'USER' end,
    coalesce(new.raw_user_meta_data->>'avatar_url', new.raw_user_meta_data->>'picture'),
    new.raw_user_meta_data->>'city',
    new.raw_user_meta_data->>'bio',
    new.raw_user_meta_data->>'travel_personality',
    coalesce((new.raw_user_meta_data->>'interests')::text[], '{}'),
    new.raw_user_meta_data->>'budget',
    new.raw_user_meta_data->>'group_preference',
    coalesce(new.raw_user_meta_data->'lifestyle', '{}'::jsonb),
    coalesce(new.raw_user_meta_data->>'profile_visibility', 'PUBLIC'),
    false
  )
  on conflict (id) do update
  set full_name = excluded.full_name,
      email = excluded.email,
      account_type = case
        when public.profiles.account_type = 'AGENCY' then 'AGENCY'
        else excluded.account_type
      end,
      updated_at = now();
  return new;
end;
$$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
after insert on auth.users
for each row execute procedure public.handle_new_user();

create table if not exists public.organizer_trust_scores (
  organizer_id uuid primary key references public.profiles(id) on delete cascade,
  score integer not null default 0 check (score between 0 and 100),
  formula_version integer not null default 1,
  identity_verified boolean not null default false,
  organizer_verified boolean not null default false,
  reviewed_previous_experience boolean not null default false,
  completed_trips integer not null default 0 check (completed_trips >= 0),
  participant_review_count integer not null default 0 check (participant_review_count >= 0),
  community_rating numeric(3,2),
  trip_completion_rate numeric(5,4),
  updated_at timestamptz not null default now()
);
alter table public.organizer_trust_scores enable row level security;
revoke all on public.organizer_trust_scores from public, anon, authenticated;
grant select on public.organizer_trust_scores to authenticated;
drop policy if exists "Public organizer trust scores are readable" on public.organizer_trust_scores;
create policy "Public organizer trust scores are readable"
  on public.organizer_trust_scores for select to authenticated
  using (organizer_verified);

create table if not exists public.trip_reviews (
  id uuid primary key default gen_random_uuid(),
  trip_id uuid not null references public.trips(id) on delete cascade,
  participant_id uuid not null references public.profiles(id) on delete cascade,
  subject_user_id uuid references public.profiles(id) on delete cascade,
  subject_agency_id uuid references public.agency_profiles(id) on delete cascade,
  rating integer not null check (rating between 1 and 5),
  review text not null check (char_length(trim(review)) between 10 and 3000),
  category_ratings jsonb not null default '{}'::jsonb,
  status text not null default 'ACTIVE' check (status in ('ACTIVE', 'HIDDEN', 'REMOVED')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (trip_id, participant_id, subject_user_id),
  unique (trip_id, participant_id, subject_agency_id),
  check (
    (case when subject_user_id is not null then 1 else 0 end
     + case when subject_agency_id is not null then 1 else 0 end) = 1
  )
);
create index if not exists trip_reviews_subject_user_idx
  on public.trip_reviews(subject_user_id, status, created_at desc);
create index if not exists trip_reviews_subject_agency_idx
  on public.trip_reviews(subject_agency_id, status, created_at desc);
alter table public.trip_reviews enable row level security;
revoke all on public.trip_reviews from public, anon, authenticated;
grant select on public.trip_reviews to authenticated;
grant insert, update on public.trip_reviews to authenticated;
drop policy if exists "Eligible trip participants can read and create reviews" on public.trip_reviews;
create policy "Eligible trip participants can read and create reviews"
  on public.trip_reviews for select to authenticated
  using (status = 'ACTIVE');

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
  v_completed boolean;
  v_trip_creator uuid;
  v_trip_agency uuid;
begin
  if auth.uid() is null then raise exception 'Sign in to submit a review.' using errcode = '42501'; end if;
  if p_rating is null or p_rating not between 1 and 5
    or char_length(trim(coalesce(p_review, ''))) not between 10 and 3000
    or ((case when p_subject_user_id is not null then 1 else 0 end
         + case when p_subject_agency_id is not null then 1 else 0 end) <> 1) then
    raise exception 'Review details are invalid.' using errcode = '22023';
  end if;

  select t.created_by, t.publisher_agency_id
  into v_trip_creator, v_trip_agency
  from public.trips t
  where t.id = p_trip_id
    and t.status = 'ARCHIVED';
  if not found then raise exception 'Reviews require a completed trip.' using errcode = 'P0002'; end if;

  select exists (
    select 1 from public.trip_members m
    where m.trip_id = p_trip_id and m.user_id = auth.uid() and m.status = 'APPROVED'
  ) into v_completed;
  if not v_completed then raise exception 'Only confirmed trip participants can submit reviews.' using errcode = '42501'; end if;
  if p_subject_user_id is not null and (p_subject_user_id = auth.uid() or p_subject_user_id <> v_trip_creator) then
    raise exception 'The selected organizer did not lead this trip.' using errcode = '42501';
  end if;
  if p_subject_agency_id is not null and p_subject_agency_id <> v_trip_agency then
    raise exception 'The selected agency did not publish this trip.' using errcode = '42501';
  end if;

  insert into public.trip_reviews (
    trip_id, participant_id, subject_user_id, subject_agency_id, rating, review, category_ratings
  ) values (
    p_trip_id, auth.uid(), p_subject_user_id, p_subject_agency_id, p_rating, trim(p_review), p_category_ratings
  )
  returning id into v_review_id;
  if v_review_id is null then
    raise exception 'A review already exists for this trip and subject.' using errcode = '23505';
  end if;
  return v_review_id;
end;
$$;
revoke all on function public.submit_trip_review(uuid, uuid, uuid, integer, text, jsonb) from public, anon;
grant execute on function public.submit_trip_review(uuid, uuid, uuid, integer, text, jsonb) to authenticated;

create table if not exists public.review_reports (
  id uuid primary key default gen_random_uuid(),
  review_id uuid not null references public.trip_reviews(id) on delete cascade,
  reporter_id uuid not null references public.profiles(id) on delete cascade,
  reason text not null check (char_length(trim(reason)) between 3 and 1000),
  status text not null default 'PENDING' check (status in ('PENDING', 'RESOLVED', 'DISMISSED')),
  reviewer_note text,
  reviewed_by uuid references public.profiles(id),
  reviewed_at timestamptz,
  created_at timestamptz not null default now(),
  unique (review_id, reporter_id)
);
alter table public.review_reports enable row level security;
revoke all on public.review_reports from public, anon, authenticated;
grant insert, select on public.review_reports to authenticated;
drop policy if exists "Users can report reviews once" on public.review_reports;
create policy "Users can report reviews once"
  on public.review_reports for insert to authenticated
  with check (reporter_id = auth.uid());
