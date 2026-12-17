create extension if not exists "pgcrypto";

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text not null default '',
  email text not null,
  age integer,
  role text not null default 'USER' check (role in ('USER','TRAVEL_AGENT','ADMIN')),
  onboarding_complete boolean not null default false,
  avatar_url text,
  city text,
  bio text,
  travel_personality text,
  interests text[] default '{}',
  budget text,
  group_preference text,
  lifestyle jsonb default '{}'::jsonb,
  upi_id text,
  upi_verified boolean not null default false,
  profile_visibility text default 'PUBLIC' check (profile_visibility in ('PUBLIC','FRIENDS_ONLY','PRIVATE')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.profiles
  add column if not exists account_type text not null default 'USER'
  check (account_type in ('USER','AGENCY')),
  add column if not exists travel_prompts jsonb not null default '{}'::jsonb,
  add column if not exists trust_score integer not null default 0
  check (trust_score between 0 and 100),
  add column if not exists trust_score_version integer not null default 1;

-- `CREATE TABLE IF NOT EXISTS` does not update an already-existing table.
-- Keep existing installations in sync before the view and auth trigger use these fields.
alter table public.profiles add column if not exists full_name text not null default '';
alter table public.profiles add column if not exists email text not null default '';
alter table public.profiles add column if not exists age integer;
alter table public.profiles add column if not exists role text not null default 'USER';
alter table public.profiles add column if not exists onboarding_complete boolean not null default false;
alter table public.profiles add column if not exists avatar_url text;
alter table public.profiles add column if not exists city text;
alter table public.profiles add column if not exists bio text;
alter table public.profiles add column if not exists travel_personality text;
alter table public.profiles add column if not exists interests text[] not null default '{}';
alter table public.profiles add column if not exists budget text;
alter table public.profiles add column if not exists group_preference text;
alter table public.profiles add column if not exists lifestyle jsonb not null default '{}'::jsonb;
alter table public.profiles add column if not exists upi_id text;
alter table public.profiles add column if not exists upi_verified boolean not null default false;
alter table public.profiles add column if not exists profile_visibility text not null default 'PUBLIC';
alter table public.profiles add column if not exists identity_verified boolean not null default false;
alter table public.profiles add column if not exists created_at timestamptz not null default now();
alter table public.profiles add column if not exists updated_at timestamptz not null default now();

create or replace view public.public_profiles with (security_barrier = true) as
select id, full_name, age, avatar_url, city, bio, travel_personality, interests, budget,
       group_preference, lifestyle, identity_verified, account_type, role, travel_prompts
from public.profiles
where profile_visibility = 'PUBLIC';

grant select on public.public_profiles to authenticated;

alter table public.profiles enable row level security;
drop policy if exists "Authenticated users can read public profiles" on public.profiles;
drop policy if exists "Users can read their own profile" on public.profiles;
create policy "Users can read their own profile" on public.profiles
  for select to authenticated using (id = auth.uid());
drop policy if exists "Users can create their own profile" on public.profiles;
create policy "Users can create their own profile" on public.profiles
  for insert to authenticated with check (id = auth.uid());
drop policy if exists "Users can update their own profile" on public.profiles;
create policy "Users can update their own profile" on public.profiles
  for update to authenticated using (id = auth.uid()) with check (id = auth.uid());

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
    new.account_type := coalesce(new.account_type, 'USER');
  elsif tg_op = 'UPDATE' and auth.uid() = old.id then
    if new.role is distinct from old.role
      or new.identity_verified is distinct from old.identity_verified
      or new.upi_verified is distinct from old.upi_verified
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
  before insert or update of role, identity_verified, upi_verified on public.profiles
  for each row execute function public.prevent_profile_privilege_changes();

create table if not exists public.trips (
  id uuid primary key default gen_random_uuid(),
  created_by uuid not null references public.profiles(id) on delete cascade,
  title text not null,
  destination text not null,
  start_date date,
  end_date date,
  category text not null default 'TRIP' check (category in ('TRIP','TRAVEL_DATE','COMMUNITY')),
  description text,
  status text not null default 'OPEN' check (status in ('DRAFT','OPEN','FULL','ARCHIVED')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  rules text
);

-- Existing installations may already have `trips`; add every public-listing
-- field before creating the view that depends on them.
alter table public.trips add column if not exists visibility text not null default 'PUBLIC';
alter table public.trips add column if not exists rules text;
alter table public.trips add column if not exists trip_type text;
alter table public.trips add column if not exists max_members integer not null default 8;
alter table public.trips add column if not exists cover_image text;
alter table public.trips add column if not exists activities text[] not null default '{}';
alter table public.trips add column if not exists budget_accommodation numeric not null default 0;
alter table public.trips add column if not exists budget_transport numeric not null default 0;
alter table public.trips add column if not exists budget_food numeric not null default 0;
alter table public.trips add column if not exists budget_activities numeric not null default 0;
alter table public.trips add column if not exists budget_other numeric not null default 0;
alter table public.trips add column if not exists gender_preference text not null default 'Mixed';
alter table public.trips add column if not exists smoking_friendly boolean not null default false;
alter table public.trips add column if not exists drinking_friendly boolean not null default false;
alter table public.trips add column if not exists food_preference text not null default 'Any'
  check (food_preference in ('Any','Vegetarian','Non-vegetarian','Vegan'));
alter table public.trips drop constraint if exists trips_status_check;
alter table public.trips add constraint trips_status_check
  check (status in ('DRAFT','OPEN','FULL','ARCHIVED'));
alter table public.trips drop constraint if exists trips_max_members_check;
alter table public.trips add constraint trips_max_members_check
  check (max_members is not null and max_members between 2 and 50) not valid;

create table if not exists public.trip_members (
  id uuid primary key default gen_random_uuid(),
  trip_id uuid not null references public.trips(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  role text not null default 'MEMBER' check (role in ('OWNER','MEMBER')),
  status text not null default 'PENDING' check (status in ('PENDING','APPROVED','REJECTED')),
  created_at timestamptz not null default now(),
  unique (trip_id, user_id)
);

create or replace function public.add_trip_owner_membership()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  insert into public.trip_members (trip_id, user_id, role, status)
  values (new.id, new.created_by, 'OWNER', 'APPROVED')
  on conflict (trip_id, user_id) do nothing;
  return new;
end;
$$;
drop trigger if exists add_trip_owner_membership on public.trips;
create trigger add_trip_owner_membership
  after insert on public.trips
  for each row execute function public.add_trip_owner_membership();

create or replace function public.enforce_trip_member_capacity()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  trip_capacity integer;
  approved_members integer;
begin
  if new.status <> 'APPROVED' then
    return new;
  end if;

  if tg_op = 'UPDATE' and old.status = 'APPROVED' then
    return new;
  end if;

  select max_members into trip_capacity
  from public.trips
  where id = new.trip_id
  for update;

  select count(*) into approved_members
  from public.trip_members
  where trip_id = new.trip_id and status = 'APPROVED';

  if trip_capacity is null or approved_members >= trip_capacity then
    raise exception 'This trip has reached its member limit.'
      using errcode = '23514';
  end if;

  return new;
end;
$$;
drop trigger if exists enforce_trip_member_capacity on public.trip_members;
create trigger enforce_trip_member_capacity
  before insert or update of status on public.trip_members
  for each row execute function public.enforce_trip_member_capacity();

create or replace function public.prevent_trip_capacity_below_approved_members()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  approved_members integer;
begin
  select count(*) into approved_members
  from public.trip_members
  where trip_id = new.id and status = 'APPROVED';

  if new.max_members < approved_members then
    raise exception 'Maximum group size cannot be lower than the current approved member count.'
      using errcode = '23514';
  end if;

  return new;
end;
$$;
drop trigger if exists prevent_trip_capacity_below_approved_members on public.trips;
create trigger prevent_trip_capacity_below_approved_members
  before update of max_members on public.trips
  for each row execute function public.prevent_trip_capacity_below_approved_members();

create or replace function public.is_trip_owner(p_trip_id uuid, p_user_id uuid default auth.uid())
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (select 1 from public.trips t where t.id = p_trip_id and t.created_by = p_user_id);
$$;

create or replace function public.is_approved_trip_member(p_trip_id uuid, p_user_id uuid default auth.uid())
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.trip_members tm
    where tm.trip_id = p_trip_id and tm.user_id = p_user_id and tm.status = 'APPROVED'
  );
$$;

create or replace function public.is_public_open_trip(p_trip_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.trips t
    where t.id = p_trip_id and t.visibility = 'PUBLIC' and t.status = 'OPEN'
  );
$$;

create or replace function public.can_manage_trips(p_user_id uuid default auth.uid())
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.profiles p
    where p.id = p_user_id and p.role in ('TRAVEL_AGENT','ADMIN')
  );
$$;

create or replace function public.can_view_trip_member_profile(p_profile_id uuid, p_viewer_id uuid default auth.uid())
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select p_profile_id = p_viewer_id or exists (
    select 1 from public.trips t
    where (t.created_by = p_viewer_id or public.is_approved_trip_member(t.id, p_viewer_id))
      and (t.created_by = p_profile_id or public.is_approved_trip_member(t.id, p_profile_id))
  );
$$;

revoke all on function public.is_trip_owner(uuid, uuid) from public, anon;
revoke all on function public.is_approved_trip_member(uuid, uuid) from public, anon;
revoke all on function public.is_public_open_trip(uuid) from public, anon;
revoke all on function public.can_manage_trips(uuid) from public, anon;
revoke all on function public.can_view_trip_member_profile(uuid, uuid) from public, anon;
grant execute on function public.is_trip_owner(uuid, uuid) to authenticated;
grant execute on function public.is_approved_trip_member(uuid, uuid) to authenticated;
grant execute on function public.is_public_open_trip(uuid) to authenticated;
grant execute on function public.can_manage_trips(uuid) to authenticated;
grant execute on function public.can_view_trip_member_profile(uuid, uuid) to authenticated;

create or replace view public.trip_member_profiles with (security_barrier = true) as
select p.id, p.full_name, p.age, p.avatar_url, p.city, p.bio, p.travel_personality, p.interests, p.upi_id
from public.profiles p
where public.can_view_trip_member_profile(p.id, auth.uid());
grant select on public.trip_member_profiles to authenticated;

-- Trip creation must be scoped to the authenticated owner. The app then inserts
-- that owner's approved membership, while join requests are pending memberships.
alter table public.trips enable row level security;
drop policy if exists "Authenticated users can read open trips and their own trips" on public.trips;
create policy "Authenticated users can read open trips and their own trips" on public.trips
  for select to authenticated
  using (
    (visibility = 'PUBLIC' and status in ('OPEN','FULL'))
    or created_by = auth.uid()
    or public.is_approved_trip_member(id, auth.uid())
  );
drop policy if exists "Users can create trips as themselves" on public.trips;
create policy "Users can create trips as themselves" on public.trips
  for insert to authenticated
  with check (created_by = auth.uid() and public.can_manage_trips(auth.uid()));
drop policy if exists "Owners can update their trips" on public.trips;
create policy "Owners can update their trips" on public.trips
  for update to authenticated
  using (created_by = auth.uid())
  with check (created_by = auth.uid());
drop policy if exists "Owners can delete their trips" on public.trips;
create policy "Owners can delete their trips" on public.trips
  for delete to authenticated
  using (created_by = auth.uid());

alter table public.trip_members enable row level security;
drop policy if exists "Users can read their memberships and trip owner memberships" on public.trip_members;
create policy "Users can read their memberships and trip owner memberships" on public.trip_members
  for select to authenticated
  using (
    user_id = auth.uid()
    or public.is_trip_owner(trip_id, auth.uid())
    or public.is_approved_trip_member(trip_id, auth.uid())
    or public.is_public_open_trip(trip_id)
  );
drop policy if exists "Users can join or request their own trips" on public.trip_members;
create policy "Users can join or request their own trips" on public.trip_members
  for insert to authenticated
  with check (
    (user_id = auth.uid() and role = 'OWNER' and status = 'APPROVED'
      and public.is_trip_owner(trip_id, auth.uid()))
    or
    (user_id = auth.uid() and role = 'MEMBER' and status = 'PENDING'
      and public.is_public_open_trip(trip_id))
  );
drop policy if exists "Trip owners and pending members can update memberships" on public.trip_members;
create policy "Trip owners and pending members can update memberships" on public.trip_members
  for update to authenticated
  using (
    (user_id = auth.uid() and role = 'MEMBER' and status in ('PENDING', 'REJECTED'))
    or public.is_trip_owner(trip_id, auth.uid())
  )
  with check (
    (user_id = auth.uid() and role = 'MEMBER' and status = 'PENDING')
    or public.is_trip_owner(trip_id, auth.uid())
  );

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
  where t.status = 'OPEN' and t.visibility = 'PUBLIC';

grant select on public.public_trip_groups to authenticated;

create table if not exists public.travel_requests (
  id uuid primary key default gen_random_uuid(),
  sender_id uuid not null references public.profiles(id) on delete cascade,
  recipient_id uuid not null references public.profiles(id) on delete cascade,
  request_type text not null default 'JOIN' check (request_type in ('JOIN','MATCH')),
  status text not null default 'PENDING' check (status in ('PENDING','APPROVED','REJECTED')),
  created_at timestamptz not null default now()
);

alter table public.travel_requests enable row level security;
drop policy if exists "Users can read their requests" on public.travel_requests;
create policy "Users can read their requests" on public.travel_requests
  for select to authenticated using (sender_id = auth.uid() or recipient_id = auth.uid());
drop policy if exists "Users can send requests as themselves" on public.travel_requests;
create policy "Users can send requests as themselves" on public.travel_requests
  for insert to authenticated with check (sender_id = auth.uid() and sender_id <> recipient_id);
drop policy if exists "Recipients can respond to requests" on public.travel_requests;
create policy "Recipients can respond to requests" on public.travel_requests
  for update to authenticated using (recipient_id = auth.uid() and status = 'PENDING')
  with check (recipient_id = auth.uid());

create table if not exists public.community_posts (
  id uuid primary key default gen_random_uuid(),
  author_id uuid not null references public.profiles(id) on delete cascade,
  body text not null check (char_length(trim(body)) between 1 and 4000),
  location text,
  image_url text,
  created_at timestamptz not null default now()
);

alter table public.community_posts add column if not exists image_url text;

create table if not exists public.community_post_likes (
  post_id uuid not null references public.community_posts(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (post_id, user_id)
);

create table if not exists public.community_comments (
  id uuid primary key default gen_random_uuid(),
  post_id uuid not null references public.community_posts(id) on delete cascade,
  author_id uuid not null references public.profiles(id) on delete cascade,
  body text not null check (char_length(trim(body)) between 1 and 2000),
  created_at timestamptz not null default now()
);

alter table public.community_posts enable row level security;
alter table public.community_post_likes enable row level security;
alter table public.community_comments enable row level security;
drop policy if exists "Authenticated users can read community posts" on public.community_posts;
create policy "Authenticated users can read community posts" on public.community_posts
  for select to authenticated using (true);
drop policy if exists "Users can create their own community posts" on public.community_posts;
create policy "Users can create their own community posts" on public.community_posts
  for insert to authenticated with check (author_id = auth.uid());
drop policy if exists "Authors can update their own community posts" on public.community_posts;
create policy "Authors can update their own community posts" on public.community_posts
  for update to authenticated using (author_id = auth.uid())
  with check (author_id = auth.uid());
drop policy if exists "Authors can delete their community posts" on public.community_posts;
create policy "Authors can delete their community posts" on public.community_posts
  for delete to authenticated using (author_id = auth.uid());
drop policy if exists "Authenticated users can read community likes" on public.community_post_likes;
create policy "Authenticated users can read community likes" on public.community_post_likes
  for select to authenticated using (true);
drop policy if exists "Users can like posts as themselves" on public.community_post_likes;
create policy "Users can like posts as themselves" on public.community_post_likes
  for insert to authenticated with check (user_id = auth.uid());
drop policy if exists "Users can remove their own likes" on public.community_post_likes;
create policy "Users can remove their own likes" on public.community_post_likes
  for delete to authenticated using (user_id = auth.uid());
drop policy if exists "Authenticated users can read community comments" on public.community_comments;
create policy "Authenticated users can read community comments" on public.community_comments
  for select to authenticated using (true);
drop policy if exists "Users can comment as themselves" on public.community_comments;
create policy "Users can comment as themselves" on public.community_comments
  for insert to authenticated with check (author_id = auth.uid());

create index if not exists community_posts_created_idx on public.community_posts(created_at desc);
create index if not exists community_comments_post_created_idx on public.community_comments(post_id, created_at);

-- Community image uploads use a public bucket for rendering post image URLs.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('community-images', 'community-images', true, 5242880, array['image/jpeg', 'image/png', 'image/webp', 'image/gif'])
on conflict (id) do update
set public = excluded.public,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "Community images are publicly viewable" on storage.objects;
create policy "Community images are publicly viewable" on storage.objects
  for select to public using (bucket_id = 'community-images');
drop policy if exists "Users can upload their own community images" on storage.objects;
create policy "Users can upload their own community images" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'community-images' and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists "Users can update their own community images" on storage.objects;
create policy "Users can update their own community images" on storage.objects
  for update to authenticated
  using (bucket_id = 'community-images' and (storage.foldername(name))[1] = auth.uid()::text)
  with check (bucket_id = 'community-images' and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists "Users can delete their own community images" on storage.objects;
create policy "Users can delete their own community images" on storage.objects
  for delete to authenticated
  using (bucket_id = 'community-images' and (storage.foldername(name))[1] = auth.uid()::text);

-- Public read URLs are used for trip covers and profile avatars. Writes stay
-- scoped to the authenticated user's own top-level folder.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('trip-media', 'trip-media', true, 10485760, array['image/jpeg', 'image/png', 'image/webp', 'image/avif'])
on conflict (id) do update
set public = excluded.public,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "Trip media is publicly viewable" on storage.objects;
create policy "Trip media is publicly viewable" on storage.objects
  for select to public using (bucket_id = 'trip-media');
drop policy if exists "Users can upload their own trip media" on storage.objects;
create policy "Users can upload their own trip media" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'trip-media' and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists "Users can update their own trip media" on storage.objects;
create policy "Users can update their own trip media" on storage.objects
  for update to authenticated
  using (bucket_id = 'trip-media' and (storage.foldername(name))[1] = auth.uid()::text)
  with check (bucket_id = 'trip-media' and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists "Users can delete their own trip media" on storage.objects;
create policy "Users can delete their own trip media" on storage.objects
  for delete to authenticated
  using (bucket_id = 'trip-media' and (storage.foldername(name))[1] = auth.uid()::text);

-- Identity evidence is private, not a public-media asset. Do not make this
-- bucket public and never expose document URLs to public profile views.
create table if not exists public.identity_verifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null unique references public.profiles(id) on delete cascade,
  legal_name text not null check (char_length(trim(legal_name)) between 2 and 160),
  document_type text not null default 'AADHAAR' check (document_type in ('AADHAAR')),
  aadhaar_last4 text not null check (aadhaar_last4 ~ '^[0-9]{4}$'),
  aadhaar_image_path text not null,
  selfie_image_path text not null,
  status text not null default 'PENDING' check (status in ('PENDING','APPROVED','REJECTED')),
  reviewer_note text,
  submitted_at timestamptz not null default now(),
  reviewed_at timestamptz,
  reviewed_by uuid references public.profiles(id)
);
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
drop trigger if exists prevent_identity_review_field_changes on public.identity_verifications;
create trigger prevent_identity_review_field_changes
  before insert or update on public.identity_verifications
  for each row execute function public.prevent_identity_review_field_changes();

create or replace function public.sync_identity_verification_status()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  update public.profiles
  set identity_verified = (new.status = 'APPROVED'), updated_at = now()
  where id = new.user_id;
  return new;
end;
$$;
drop trigger if exists sync_identity_verification_status on public.identity_verifications;
create trigger sync_identity_verification_status
  after insert or update of status on public.identity_verifications
  for each row execute function public.sync_identity_verification_status();

create index if not exists identity_verifications_status_submitted_idx
  on public.identity_verifications(status, submitted_at desc);
alter table public.identity_verifications enable row level security;
create or replace function public.is_platform_admin()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (select 1 from public.profiles p where p.id = auth.uid() and p.role = 'ADMIN');
$$;
revoke all on function public.is_platform_admin() from public, anon;
grant execute on function public.is_platform_admin() to authenticated;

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

drop policy if exists "Users can read their own identity verification" on public.identity_verifications;
create policy "Users can read their own identity verification" on public.identity_verifications
  for select to authenticated using (user_id = auth.uid() or public.is_platform_admin());
drop policy if exists "Admins can review identity verifications" on public.identity_verifications;
drop policy if exists "Users can update their own pending identity verification" on public.identity_verifications;
create policy "Users can update their own pending identity verification" on public.identity_verifications
  for update to authenticated using (user_id = auth.uid() and status in ('PENDING','REJECTED'))
  with check (user_id = auth.uid() and status = 'PENDING');
drop policy if exists "Users can submit their own identity verification" on public.identity_verifications;
create policy "Users can submit their own identity verification" on public.identity_verifications
  for insert to authenticated with check (user_id = auth.uid() and status = 'PENDING');
drop policy if exists "Users can update their own pending identity verification" on public.identity_verifications;
create policy "Users can update their own pending identity verification" on public.identity_verifications
  for update to authenticated using (user_id = auth.uid() and status in ('PENDING','REJECTED'))
  with check (user_id = auth.uid() and status = 'PENDING');

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('identity-verification', 'identity-verification', false, 10485760, array['application/pdf', 'image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do update
set public = false,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "Users can upload their own verification files" on storage.objects;
create policy "Users can upload their own verification files" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'identity-verification' and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists "Users can read their own verification files" on storage.objects;
create policy "Users can read their own verification files" on storage.objects
  for select to authenticated
  using (bucket_id = 'identity-verification' and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists "Users can replace their own verification files" on storage.objects;
create policy "Users can replace their own verification files" on storage.objects
  for update to authenticated
  using (bucket_id = 'identity-verification' and (storage.foldername(name))[1] = auth.uid()::text)
  with check (bucket_id = 'identity-verification' and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists "Users can delete their own verification files" on storage.objects;
create policy "Users can delete their own verification files" on storage.objects
  for delete to authenticated
  using (bucket_id = 'identity-verification' and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists "Admins can review verification files" on storage.objects;
create policy "Admins can review verification files" on storage.objects
  for select to authenticated
  using (bucket_id = 'identity-verification' and public.is_platform_admin());

create table if not exists public.trip_messages (
  id uuid primary key default gen_random_uuid(),
  trip_id uuid not null references public.trips(id) on delete cascade,
  sender_id uuid not null references public.profiles(id) on delete cascade,
  body text not null check (char_length(trim(body)) between 1 and 4000),
  created_at timestamptz not null default now()
);

create table if not exists public.trip_itinerary_items (
  id uuid primary key default gen_random_uuid(),
  trip_id uuid not null references public.trips(id) on delete cascade,
  title text not null check (char_length(trim(title)) between 1 and 160),
  details text,
  location text,
  starts_at timestamptz,
  ends_at timestamptz,
  created_by uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now()
);

create table if not exists public.trip_files (
  id uuid primary key default gen_random_uuid(),
  trip_id uuid not null references public.trips(id) on delete cascade,
  name text not null,
  file_url text not null,
  file_type text,
  uploaded_by uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now()
);

create table if not exists public.trip_expenses (
  id uuid primary key default gen_random_uuid(),
  trip_id uuid not null references public.trips(id) on delete cascade,
  title text not null check (char_length(trim(title)) between 1 and 160),
  amount numeric(12,2) not null check (amount > 0),
  category text not null default 'Other',
  paid_by uuid not null references public.profiles(id) on delete cascade,
  split_method text not null default 'EQUAL' check (split_method in ('EQUAL','PERCENTAGE','CUSTOM')),
  created_at timestamptz not null default now()
);

create table if not exists public.trip_expense_shares (
  expense_id uuid not null references public.trip_expenses(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  owed_amount numeric(12,2) not null check (owed_amount >= 0),
  status text not null default 'PENDING',
  primary key (expense_id, user_id)
);

alter table public.trip_expense_shares alter column status set default 'PENDING';
alter table public.trip_expense_shares drop constraint if exists trip_expense_shares_status_check;
alter table public.trip_expense_shares add constraint trip_expense_shares_status_check
  check (status in ('PENDING','PAYMENT_REPORTED','PAID'));

create table if not exists public.trip_member_locations (
  trip_id uuid not null references public.trips(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  latitude double precision not null check (latitude between -90 and 90),
  longitude double precision not null check (longitude between -180 and 180),
  accuracy_meters double precision,
  is_sharing boolean not null default true,
  updated_at timestamptz not null default now(),
  primary key (trip_id, user_id)
);

create index if not exists trip_itinerary_trip_time_idx on public.trip_itinerary_items(trip_id, starts_at);
create index if not exists trip_files_trip_created_idx on public.trip_files(trip_id, created_at desc);
create index if not exists trip_expenses_trip_created_idx on public.trip_expenses(trip_id, created_at desc);
create index if not exists trip_member_locations_recent_idx on public.trip_member_locations(trip_id, updated_at desc);

alter table public.trip_itinerary_items enable row level security;
alter table public.trip_files enable row level security;
alter table public.trip_expenses enable row level security;
alter table public.trip_expense_shares enable row level security;
alter table public.trip_member_locations enable row level security;

drop policy if exists "Approved members and owners can read itinerary" on public.trip_itinerary_items;
create policy "Approved members and owners can read itinerary" on public.trip_itinerary_items
  for select to authenticated using (
    public.is_approved_trip_member(trip_itinerary_items.trip_id, auth.uid())
    or public.is_trip_owner(trip_itinerary_items.trip_id, auth.uid())
  );
drop policy if exists "Trip owners can manage itinerary" on public.trip_itinerary_items;
drop policy if exists "Trip owners can create itinerary" on public.trip_itinerary_items;
drop policy if exists "Trip owners can update itinerary" on public.trip_itinerary_items;
drop policy if exists "Trip owners can delete itinerary" on public.trip_itinerary_items;
create policy "Trip owners can create itinerary" on public.trip_itinerary_items
  for insert to authenticated with check (
    created_by = auth.uid() and public.is_trip_owner(trip_itinerary_items.trip_id, auth.uid())
  );
drop policy if exists "Trip owners can update itinerary" on public.trip_itinerary_items;
create policy "Trip owners can update itinerary" on public.trip_itinerary_items
  for update to authenticated using (
    public.is_trip_owner(trip_itinerary_items.trip_id, auth.uid())
  ) with check (
    public.is_trip_owner(trip_itinerary_items.trip_id, auth.uid())
  );
drop policy if exists "Trip owners can delete itinerary" on public.trip_itinerary_items;
create policy "Trip owners can delete itinerary" on public.trip_itinerary_items
  for delete to authenticated using (
    public.is_trip_owner(trip_itinerary_items.trip_id, auth.uid())
  );

drop policy if exists "Approved members and owners can read trip files" on public.trip_files;
create policy "Approved members and owners can read trip files" on public.trip_files
  for select to authenticated using (
    public.is_approved_trip_member(trip_files.trip_id, auth.uid())
    or public.is_trip_owner(trip_files.trip_id, auth.uid())
  );
drop policy if exists "Trip members can add files" on public.trip_files;
create policy "Trip members can add files" on public.trip_files
  for insert to authenticated with check (
    uploaded_by = auth.uid() and (
      public.is_approved_trip_member(trip_files.trip_id, auth.uid())
      or public.is_trip_owner(trip_files.trip_id, auth.uid())
    )
  );

drop policy if exists "Trip members can read shared expenses" on public.trip_expenses;
create policy "Trip members can read shared expenses" on public.trip_expenses
  for select to authenticated using (
    public.is_approved_trip_member(trip_expenses.trip_id, auth.uid())
    or public.is_trip_owner(trip_expenses.trip_id, auth.uid())
  );
drop policy if exists "Trip members can add shared expenses" on public.trip_expenses;
create policy "Trip members can add shared expenses" on public.trip_expenses
  for insert to authenticated with check (
    paid_by = auth.uid() and (
      public.is_approved_trip_member(trip_expenses.trip_id, auth.uid())
      or public.is_trip_owner(trip_expenses.trip_id, auth.uid())
    )
  );
drop policy if exists "Payers can create expense shares" on public.trip_expense_shares;
drop policy if exists "Users can settle their own shares" on public.trip_expense_shares;
drop policy if exists "Members can report their own payments" on public.trip_expense_shares;
drop policy if exists "Payers or owners can confirm reported payments" on public.trip_expense_shares;
drop policy if exists "Members can read their expense shares" on public.trip_expense_shares;
create policy "Members can read their expense shares" on public.trip_expense_shares
  for select to authenticated using (
    user_id = auth.uid()
    or exists (
      select 1 from public.trip_expenses e
      where e.id = expense_id and (
        public.is_approved_trip_member(e.trip_id, auth.uid())
        or exists (select 1 from public.trips t where t.id = e.trip_id and t.created_by = auth.uid())
      )
    )
  );
drop policy if exists "Payers can create expense shares" on public.trip_expense_shares;
create policy "Payers can create expense shares" on public.trip_expense_shares
  for insert to authenticated with check (
    exists (select 1 from public.trip_expenses e where e.id = trip_expense_shares.expense_id and e.paid_by = auth.uid())
    and ((user_id = auth.uid() and status = 'PAID') or (user_id <> auth.uid() and status = 'PENDING'))
    and (
      public.is_approved_trip_member(
        (select e.trip_id from public.trip_expenses e where e.id = trip_expense_shares.expense_id),
        trip_expense_shares.user_id
      )
      or exists (
        select 1 from public.trip_expenses e
        where e.id = trip_expense_shares.expense_id
          and public.is_trip_owner(e.trip_id, trip_expense_shares.user_id)
      )
    )
  );
drop policy if exists "Payers or owners can confirm reported payments" on public.trip_expense_shares;
revoke update on public.trip_expense_shares from authenticated;
grant update (status) on public.trip_expense_shares to authenticated;
create policy "Members can report their own payments" on public.trip_expense_shares
  for update to authenticated
  using (user_id = auth.uid() and status = 'PENDING')
  with check (user_id = auth.uid() and status = 'PAYMENT_REPORTED');
create policy "Payers or owners can confirm reported payments" on public.trip_expense_shares
  for update to authenticated
  using (
    status = 'PAYMENT_REPORTED'
    and exists (
      select 1 from public.trip_expenses e
      where e.id = trip_expense_shares.expense_id
        and (e.paid_by = auth.uid() or public.is_trip_owner(e.trip_id, auth.uid()))
    )
  )
  with check (
    status = 'PAID'
    and exists (
      select 1 from public.trip_expenses e
      where e.id = trip_expense_shares.expense_id
        and (e.paid_by = auth.uid() or public.is_trip_owner(e.trip_id, auth.uid()))
    )
  );

create index if not exists trip_member_locations_updated_idx on public.trip_member_locations(trip_id, updated_at desc);
alter table public.trip_member_locations enable row level security;
drop policy if exists "Trip members can read shared live locations" on public.trip_member_locations;
create policy "Trip members can read shared live locations" on public.trip_member_locations
  for select to authenticated using (
    is_sharing and updated_at > now() - interval '2 hours'
    and (public.is_approved_trip_member(trip_id, auth.uid()) or public.is_trip_owner(trip_id, auth.uid()))
  );
drop policy if exists "Members can share their own location" on public.trip_member_locations;
create policy "Members can share their own location" on public.trip_member_locations
  for insert to authenticated with check (
    user_id = auth.uid() and is_sharing
    and exists (select 1 from public.trips t where t.id = trip_member_locations.trip_id)
    and (public.is_approved_trip_member(trip_id, auth.uid()) or public.is_trip_owner(trip_id, auth.uid()))
  );
drop policy if exists "Members can update their own location sharing" on public.trip_member_locations;
create policy "Members can update their own location sharing" on public.trip_member_locations
  for update to authenticated using (user_id = auth.uid() and (public.is_approved_trip_member(trip_id, auth.uid()) or public.is_trip_owner(trip_id, auth.uid())))
  with check (user_id = auth.uid() and (not is_sharing or public.is_approved_trip_member(trip_id, auth.uid()) or public.is_trip_owner(trip_id, auth.uid())));
drop policy if exists "Members can stop sharing their own location" on public.trip_member_locations;
create policy "Members can stop sharing their own location" on public.trip_member_locations
  for delete to authenticated using (user_id = auth.uid());

insert into storage.buckets (id, name, public, file_size_limit)
values ('trip-files', 'trip-files', false, 10485760)
on conflict (id) do update set public = excluded.public, file_size_limit = excluded.file_size_limit;

drop policy if exists "Trip files are publicly viewable" on storage.objects;
drop policy if exists "Approved trip members can read trip files" on storage.objects;
create policy "Approved trip members can read trip files" on storage.objects
  for select to authenticated using (
    bucket_id = 'trip-files'
    and exists (
      select 1 from public.trips t
      where t.id::text = (storage.foldername(name))[1]
        and (public.is_approved_trip_member(t.id, auth.uid()) or public.is_trip_owner(t.id, auth.uid()))
    )
  );
drop policy if exists "Approved trip members can upload trip files" on storage.objects;
create policy "Approved trip members can upload trip files" on storage.objects
  for insert to authenticated with check (
    bucket_id = 'trip-files'
    and exists (
      select 1 from public.trips t
      where t.id::text = (storage.foldername(name))[1]
        and (public.is_approved_trip_member(t.id, auth.uid()) or public.is_trip_owner(t.id, auth.uid()))
    )
  );

create table if not exists public.direct_messages (
  id uuid primary key default gen_random_uuid(),
  sender_id uuid not null references public.profiles(id) on delete cascade,
  recipient_id uuid not null references public.profiles(id) on delete cascade,
  body text not null check (char_length(trim(body)) between 1 and 4000),
  created_at timestamptz not null default now(),
  check (sender_id <> recipient_id)
);

create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.profiles (id, full_name, email, age, role, onboarding_complete, account_type, avatar_url, city, bio, travel_personality, interests, budget, group_preference, lifestyle, upi_id, upi_verified, profile_visibility, identity_verified)
  values (
    new.id,
    coalesce(new.raw_user_meta_data->>'full_name', new.raw_user_meta_data->>'name', split_part(new.email, '@', 1)),
    new.email,
    nullif(new.raw_user_meta_data->>'age', '')::integer,
    'USER',
    coalesce((new.raw_user_meta_data->>'onboarding_complete')::boolean, false),
    case when new.raw_user_meta_data->>'account_type' = 'AGENCY' then 'AGENCY' else 'USER' end,
    coalesce(new.raw_user_meta_data->>'avatar_url', new.raw_user_meta_data->>'picture'),
    new.raw_user_meta_data->>'city',
    new.raw_user_meta_data->>'bio',
    new.raw_user_meta_data->>'travel_personality',
    coalesce((new.raw_user_meta_data->>'interests')::text[], '{}'),
    new.raw_user_meta_data->>'budget',
    new.raw_user_meta_data->>'group_preference',
    coalesce(new.raw_user_meta_data->'lifestyle', '{}'::jsonb),
    new.raw_user_meta_data->>'upi_id',
    coalesce((new.raw_user_meta_data->>'upi_verified')::boolean, false),
    coalesce(new.raw_user_meta_data->>'profile_visibility', 'PUBLIC'),
    false
  )
  on conflict (id) do update
  set full_name = excluded.full_name,
      email = excluded.email,
      age = excluded.age,
      role = excluded.role,
      onboarding_complete = excluded.onboarding_complete,
      avatar_url = excluded.avatar_url,
      city = excluded.city,
      bio = excluded.bio,
      travel_personality = excluded.travel_personality,
      interests = excluded.interests,
      budget = excluded.budget,
      group_preference = excluded.group_preference,
      lifestyle = excluded.lifestyle,
      upi_id = excluded.upi_id,
      upi_verified = excluded.upi_verified,
      profile_visibility = excluded.profile_visibility,
      updated_at = now();

  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
after insert on auth.users
for each row execute procedure public.handle_new_user();

create index if not exists profiles_email_idx on public.profiles(email);
create index if not exists trips_created_by_idx on public.trips(created_by);
create index if not exists trip_members_trip_id_idx on public.trip_members(trip_id);
create index if not exists travel_requests_sender_idx on public.travel_requests(sender_id);
create index if not exists trip_messages_trip_created_idx on public.trip_messages(trip_id, created_at);
create index if not exists direct_messages_conversation_idx on public.direct_messages(sender_id, recipient_id, created_at);

alter table public.trip_messages enable row level security;
alter table public.direct_messages enable row level security;

drop policy if exists "Users can read their direct messages" on public.direct_messages;
create policy "Users can read their direct messages" on public.direct_messages
  for select to authenticated
  using (
    (sender_id = auth.uid() or recipient_id = auth.uid())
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
    and exists (
      select 1 from public.travel_requests request
      where request.request_type = 'MATCH'
        and request.status = 'APPROVED'
        and ((request.sender_id = direct_messages.sender_id and request.recipient_id = direct_messages.recipient_id)
          or (request.sender_id = direct_messages.recipient_id and request.recipient_id = direct_messages.sender_id))
    )
  );

drop policy if exists "Trip members can read messages" on public.trip_messages;
create policy "Trip members can read messages" on public.trip_messages
  for select to authenticated
  using (public.is_approved_trip_member(trip_messages.trip_id, auth.uid()) or public.is_trip_owner(trip_messages.trip_id, auth.uid()));

drop policy if exists "Approved trip members can send messages" on public.trip_messages;
create policy "Approved trip members can send messages" on public.trip_messages
  for insert to authenticated
  with check (
    sender_id = auth.uid()
    and (public.is_approved_trip_member(trip_messages.trip_id, auth.uid()) or public.is_trip_owner(trip_messages.trip_id, auth.uid()))
  );

do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'trip_messages'
  ) then
    alter publication supabase_realtime add table public.trip_messages;
  end if;
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'direct_messages'
  ) then
    alter publication supabase_realtime add table public.direct_messages;
  end if;
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'trip_member_locations'
  ) then
    alter publication supabase_realtime add table public.trip_member_locations;
  end if;
end;
$$;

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

create or replace function public.moderate_trip(p_trip_id uuid, p_action text, p_reason text)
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

  select status into previous_status from public.trips where id = p_trip_id for update;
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
insert into public.creator_subscription_plans
  (plan_code, name, price_amount, currency, duration_days, publication_limit, active)
values ('FREE', 'Free creator', 0, 'INR', 0, 1, true)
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
