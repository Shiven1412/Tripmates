alter table public.trips
  drop constraint if exists trips_status_check;
alter table public.trips
  add constraint trips_status_check
  check (status in ('DRAFT', 'OPEN', 'FULL', 'ARCHIVED', 'COMPLETED')) not valid;
alter table public.trips
  drop constraint if exists trips_valid_date_range_check;
alter table public.trips
  add constraint trips_valid_date_range_check
  check (start_date is null or end_date is null or end_date >= start_date) not valid;

alter table public.trips
  add column if not exists completed_at timestamptz,
  add column if not exists completed_by uuid references public.profiles(id);

create index if not exists trip_members_user_status_trip_idx
  on public.trip_members (user_id, status, trip_id);

create or replace function public.find_trip_membership_conflict(
  p_trip_id uuid,
  p_user_id uuid,
  p_start_date date,
  p_end_date date
)
returns table (
  conflict_trip_id uuid,
  conflict_title text,
  conflict_start_date date,
  conflict_end_date date
)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select other_trip.id, other_trip.title, other_trip.start_date, other_trip.end_date
  from public.trip_members existing_membership
  join public.trips other_trip
    on other_trip.id = existing_membership.trip_id
  where existing_membership.user_id = p_user_id
   and existing_membership.status = 'APPROVED'
   and existing_membership.trip_id <> p_trip_id
    and p_start_date is not null
    and p_end_date is not null
    and p_end_date >= current_date
    and other_trip.status in ('OPEN', 'FULL')
    and other_trip.start_date is not null
    and other_trip.end_date is not null
    and other_trip.end_date >= current_date
    and p_start_date <= other_trip.end_date
    and p_end_date >= other_trip.start_date
  order by other_trip.start_date, other_trip.id
  limit 1;
$$;
revoke all on function public.find_trip_membership_conflict(uuid, uuid, date, date) from public, anon, authenticated;

create or replace function public.raise_trip_membership_conflict(
  p_trip_id uuid,
  p_user_id uuid,
  p_start_date date,
  p_end_date date
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_conflict record;
begin
  select * into v_conflict
  from public.find_trip_membership_conflict(p_trip_id, p_user_id, p_start_date, p_end_date);

  if found then
    raise exception 'You already have a trip scheduled during these dates. You cannot join overlapping trips.'
      using errcode = '23514',
            detail = format(
              'TRIP_DATE_CONFLICT|%s|%s|%s|%s',
              v_conflict.conflict_trip_id,
              v_conflict.conflict_title,
              v_conflict.conflict_start_date,
              v_conflict.conflict_end_date
            );
  end if;
end;
$$;
revoke all on function public.raise_trip_membership_conflict(uuid, uuid, date, date) from public, anon, authenticated;

create or replace function public.prevent_conflicting_trip_memberships()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_trip public.trips%rowtype;
begin
  if new.status not in ('PENDING', 'APPROVED')
    or (tg_op = 'UPDATE'
      and new.status = old.status
      and new.trip_id = old.trip_id
      and new.user_id = old.user_id) then
    return new;
  end if;

  perform pg_advisory_xact_lock(hashtextextended(new.user_id::text, 726164));

  select * into v_trip
  from public.trips
  where id = new.trip_id;
  if not found then
    return new;
  end if;

  if new.status = 'APPROVED'
    and new.role = 'MEMBER'
    and v_trip.status not in ('OPEN', 'FULL') then
    raise exception 'Membership cannot be approved for a trip that is not open.'
      using errcode = '23514';
  end if;

  if v_trip.start_date is not null
    and v_trip.end_date is not null
    and v_trip.end_date >= current_date
    and v_trip.status in ('OPEN', 'FULL') then
    perform public.raise_trip_membership_conflict(
      new.trip_id, new.user_id, v_trip.start_date, v_trip.end_date
    );
  end if;

  return new;
end;
$$;
revoke all on function public.prevent_conflicting_trip_memberships() from public, anon, authenticated;
drop trigger if exists prevent_conflicting_trip_memberships on public.trip_members;
create trigger prevent_conflicting_trip_memberships
  before insert or update of trip_id, user_id, status on public.trip_members
  for each row execute function public.prevent_conflicting_trip_memberships();

create or replace function public.prevent_conflicting_trip_date_changes()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_user_id uuid;
begin
  if new.start_date is not distinct from old.start_date
    and new.end_date is not distinct from old.end_date
    and new.status is not distinct from old.status then
    return new;
  end if;

  if old.status = 'COMPLETED'
    and (new.start_date is distinct from old.start_date
      or new.end_date is distinct from old.end_date) then
    raise exception 'Completed trip dates cannot be changed.'
      using errcode = '42501';
  end if;

  if new.start_date is not null and new.end_date is not null
    and new.end_date < new.start_date then
    raise exception 'The trip end date cannot be before its start date.'
      using errcode = '23514';
  end if;

  if new.status in ('OPEN', 'FULL')
    and new.start_date is not null
    and new.end_date is not null
    and new.end_date >= current_date then
    for v_user_id in
      select membership.user_id
      from public.trip_members membership
      where membership.trip_id = new.id
        and membership.status = 'APPROVED'
      order by membership.user_id
    loop
      perform pg_advisory_xact_lock(hashtextextended(v_user_id::text, 726164));
      perform public.raise_trip_membership_conflict(
        new.id, v_user_id, new.start_date, new.end_date
      );
    end loop;
  end if;

  return new;
end;
$$;
revoke all on function public.prevent_conflicting_trip_date_changes() from public, anon, authenticated;
drop trigger if exists prevent_conflicting_trip_date_changes on public.trips;
create trigger prevent_conflicting_trip_date_changes
  before update of start_date, end_date, status on public.trips
  for each row execute function public.prevent_conflicting_trip_date_changes();

create or replace function public.get_trip_join_conflict(
  p_trip_id uuid,
  p_user_id uuid default auth.uid()
)
returns table (
  conflict_trip_id uuid,
  conflict_title text,
  conflict_start_date date,
  conflict_end_date date
)
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_start_date date;
  v_end_date date;
begin
  if p_user_id is distinct from auth.uid()
    and not public.is_trip_owner(p_trip_id, auth.uid())
    and not public.is_platform_admin() then
    raise exception 'Not authorized to inspect this trip membership conflict.'
      using errcode = '42501';
  end if;

  select trip.start_date, trip.end_date
  into v_start_date, v_end_date
  from public.trips trip
  where trip.id = p_trip_id;

  return query
  select conflict.conflict_trip_id, conflict.conflict_title,
         conflict.conflict_start_date, conflict.conflict_end_date
  from public.find_trip_membership_conflict(
    p_trip_id, p_user_id, v_start_date, v_end_date
  ) conflict;
end;
$$;
revoke all on function public.get_trip_join_conflict(uuid, uuid) from public, anon;
grant execute on function public.get_trip_join_conflict(uuid, uuid) to authenticated;

create or replace function public.respond_to_trip_join_request(
  p_trip_id uuid,
  p_requester_id uuid,
  p_accept boolean
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_status text;
begin
  if not public.is_trip_owner(p_trip_id, auth.uid()) then
    raise exception 'Only the trip organizer can respond to join requests.'
      using errcode = '42501';
  end if;

  select status into v_status
  from public.trip_members
  where trip_id = p_trip_id
    and user_id = p_requester_id
    and role = 'MEMBER'
  for update;

  if not found or v_status <> 'PENDING' then
    raise exception 'This join request is no longer pending.'
      using errcode = 'P0002';
  end if;

  update public.trip_members
  set status = case when p_accept then 'APPROVED' else 'REJECTED' end
  where trip_id = p_trip_id
    and user_id = p_requester_id
    and role = 'MEMBER'
    and status = 'PENDING';
end;
$$;
revoke all on function public.respond_to_trip_join_request(uuid, uuid, boolean) from public, anon;
grant execute on function public.respond_to_trip_join_request(uuid, uuid, boolean) to authenticated;

create or replace function public.admin_trip_membership_conflicts()
returns table (
  requested_trip_id uuid,
  requested_trip_title text,
  requester_id uuid,
  requester_name text,
  requested_start_date date,
  requested_end_date date,
  conflict_trip_id uuid,
  conflict_trip_title text,
  conflict_start_date date,
  conflict_end_date date
)
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
begin
  if not public.is_platform_admin() then
    raise exception 'Only platform administrators can inspect trip conflicts.'
      using errcode = '42501';
  end if;

  return query
  select requested.id,
         requested.title,
         pending.user_id,
         coalesce(profile.full_name, 'Traveler'),
         requested.start_date,
         requested.end_date,
         conflict.conflict_trip_id,
         conflict.conflict_title,
         conflict.conflict_start_date,
         conflict.conflict_end_date
  from public.trip_members pending
  join public.trips requested on requested.id = pending.trip_id
  join public.profiles profile on profile.id = pending.user_id
  cross join lateral public.find_trip_membership_conflict(
    requested.id, pending.user_id, requested.start_date, requested.end_date
  ) conflict
  where pending.role = 'MEMBER'
    and pending.status = 'PENDING'
  order by pending.created_at desc;
end;
$$;
revoke all on function public.admin_trip_membership_conflicts() from public, anon;
grant execute on function public.admin_trip_membership_conflicts() to authenticated;

create or replace function public.prevent_direct_trip_completion()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if tg_op = 'INSERT' then
    if new.status = 'COMPLETED'
      or new.completed_at is not null
      or new.completed_by is not null then
      raise exception 'Trips must be completed through the authorized completion workflow.'
        using errcode = '42501';
    end if;
    return new;
  end if;

  if (new.status = 'COMPLETED' and old.status is distinct from 'COMPLETED'
      or new.completed_at is distinct from old.completed_at
      or new.completed_by is distinct from old.completed_by)
    and current_setting('fello.allow_trip_completion', true) is distinct from 'on' then
    raise exception 'Use the authorized complete_trip operation to record a completed trip.'
      using errcode = '42501';
  end if;
  if old.status = 'COMPLETED' and new.status is distinct from 'COMPLETED' then
    raise exception 'Completed trips cannot be reopened.'
      using errcode = '42501';
  end if;
  return new;
end;
$$;
revoke all on function public.prevent_direct_trip_completion() from public, anon, authenticated;
drop trigger if exists prevent_direct_trip_completion on public.trips;
create trigger prevent_direct_trip_completion
  before insert or update of status, completed_at, completed_by on public.trips
  for each row execute function public.prevent_direct_trip_completion();

create or replace function public.prevent_completed_trip_history_changes()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_trip_id uuid;
begin
  v_trip_id := case when tg_op = 'DELETE' then old.trip_id else new.trip_id end;
  if exists (
    select 1 from public.trips trip
    where trip.id = v_trip_id and trip.status = 'COMPLETED'
  ) then
    if tg_op = 'DELETE'
      or old.status = 'APPROVED' and new.status is distinct from old.status then
      raise exception 'Completed trip membership history cannot be changed.'
        using errcode = '42501';
    end if;
  end if;
  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$$;
revoke all on function public.prevent_completed_trip_history_changes() from public, anon, authenticated;
drop trigger if exists prevent_completed_trip_history_changes on public.trip_members;
create trigger prevent_completed_trip_history_changes
  before update or delete on public.trip_members
  for each row execute function public.prevent_completed_trip_history_changes();

create or replace function public.prevent_completed_trip_deletion()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if old.status = 'COMPLETED' then
    raise exception 'Completed trips are retained to preserve trip history and community counts.'
      using errcode = '42501';
  end if;
  return old;
end;
$$;
revoke all on function public.prevent_completed_trip_deletion() from public, anon, authenticated;
drop trigger if exists prevent_completed_trip_deletion on public.trips;
create trigger prevent_completed_trip_deletion
  before delete on public.trips
  for each row execute function public.prevent_completed_trip_deletion();

create or replace function public.complete_trip(p_trip_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_trip public.trips%rowtype;
begin
  select * into v_trip
  from public.trips
  where id = p_trip_id
  for update;

  if not found then
    raise exception 'Trip not found.' using errcode = 'P0002';
  end if;
  if not public.is_trip_owner(p_trip_id, auth.uid()) then
    raise exception 'Only the trip organizer can mark this trip completed.'
      using errcode = '42501';
  end if;
  if v_trip.status not in ('OPEN', 'FULL')
    or v_trip.end_date is null
    or v_trip.end_date >= current_date then
    raise exception 'A trip can be marked completed only after its scheduled end date.'
      using errcode = '23514';
  end if;

  perform set_config('fello.allow_trip_completion', 'on', true);
  update public.trips
  set status = 'COMPLETED',
      completed_at = now(),
      completed_by = auth.uid(),
      updated_at = now()
  where id = p_trip_id;
end;
$$;
revoke all on function public.complete_trip(uuid) from public, anon;
grant execute on function public.complete_trip(uuid) to authenticated;

create or replace view public.user_trip_completion_counts
with (security_barrier = true)
as
select profile.id as user_id,
       coalesce(participation.completed_count, 0)::integer as completed_participant_trips,
       coalesce(organization.completed_count, 0)::integer as completed_organized_trips
from public.profiles profile
left join lateral (
  select count(distinct trip.id) as completed_count
  from public.trip_members membership
  join public.trips trip on trip.id = membership.trip_id
  where membership.user_id = profile.id
    and membership.role = 'MEMBER'
    and membership.status = 'APPROVED'
    and trip.status = 'COMPLETED'
) participation on true
left join lateral (
  select count(*) as completed_count
  from public.trips trip
  where trip.created_by = profile.id
    and trip.status = 'COMPLETED'
) organization on true
where (
  profile.profile_visibility = 'PUBLIC'
  and profile.account_status = 'ACTIVE'
) or profile.id = auth.uid() or public.is_platform_admin()
;
revoke all on public.user_trip_completion_counts from public, anon;
grant select on public.user_trip_completion_counts to authenticated;

create or replace view public.public_profiles
with (security_barrier = true)
as
select profile.id,
       profile.full_name,
       profile.age,
       profile.avatar_url,
       profile.city,
       profile.bio,
       profile.travel_personality,
       profile.interests,
       profile.budget,
       profile.group_preference,
       profile.lifestyle,
       profile.identity_verified,
       profile.account_type,
       profile.role,
       profile.travel_prompts,
       profile.account_classification,
       coalesce(completion.completed_participant_trips, 0) as completed_participant_trips,
       coalesce(completion.completed_organized_trips, 0) as completed_organized_trips,
       trust.community_rating,
       coalesce(trust.organizer_verified, false) as organizer_verified
from public.profiles profile
left join public.user_trip_completion_counts completion on completion.user_id = profile.id
left join public.organizer_trust_scores trust on trust.organizer_id = profile.id
where profile.profile_visibility = 'PUBLIC'
  and profile.account_status = 'ACTIVE';
grant select on public.public_profiles to authenticated;
