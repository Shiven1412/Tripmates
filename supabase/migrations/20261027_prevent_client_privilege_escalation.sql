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
  elsif tg_op = 'UPDATE' and auth.uid() = old.id then
    if new.role is distinct from old.role
      or new.identity_verified is distinct from old.identity_verified
      or new.upi_verified is distinct from old.upi_verified then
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
  elsif tg_op = 'UPDATE' and auth.uid() = old.user_id then
    if new.user_id is distinct from old.user_id
      or new.status is distinct from 'PENDING'
      or (new.reviewer_note is distinct from old.reviewer_note and new.reviewer_note is not null)
      or (new.reviewed_at is distinct from old.reviewed_at and new.reviewed_at is not null) then
      raise exception 'Only an authorized reviewer can change verification decisions or review notes.'
        using errcode = '42501';
    end if;
  end if;

  return new;
end;
$$;

drop trigger if exists prevent_identity_review_field_changes on public.identity_verifications;
create trigger prevent_identity_review_field_changes
  before insert or update on public.identity_verifications
  for each row execute function public.prevent_identity_review_field_changes();

alter table public.trips add column if not exists rules text;
alter table public.trips drop constraint if exists trips_status_check;
alter table public.trips add constraint trips_status_check
  check (status in ('DRAFT','OPEN','FULL','ARCHIVED'));
alter table public.trips drop constraint if exists trips_max_members_check;
alter table public.trips add constraint trips_max_members_check
  check (max_members is not null and max_members between 2 and 50) not valid;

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
revoke all on function public.can_manage_trips(uuid) from public, anon;
grant execute on function public.can_manage_trips(uuid) to authenticated;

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
