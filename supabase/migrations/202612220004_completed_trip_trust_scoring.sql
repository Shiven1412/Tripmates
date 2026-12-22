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
    update public.profiles set trust_score = 0, trust_score_version = 3
      where id = p_organizer_id;
    return;
  end if;

  select count(*) filter (where trip.status = 'COMPLETED')::integer,
         count(*)::integer
  into v_completed_trips, v_total_completed_window
  from public.trips trip
  where trip.created_by = p_organizer_id
    and trip.publisher_agency_id is null
    and trip.visibility = 'PUBLIC'
    and trip.status in ('OPEN', 'FULL', 'ARCHIVED', 'COMPLETED')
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
    p_organizer_id, least(v_score, 100), 3, v_identity_verified, true,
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
      and history.formula_version = 3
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
      p_organizer_id, least(v_score, 100), 3, v_identity_verified, true,
      v_previous_experience_verified, v_completed_trips, v_review_count,
      v_average_rating, v_completion_rate, v_confirmed_violations,
      v_violation_penalty,
      'System-calculated from provider verification, approved organizer status, verified experience, completed trips, active participant reviews, completion rate, and confirmed actioned policy reports.'
    );
  end if;

  update public.profiles
  set trust_score = least(v_score, 100), trust_score_version = 3
  where id = p_organizer_id;
end;
$$;
revoke all on function public.refresh_organizer_trust_score(uuid) from public, anon, authenticated;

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
