begin;

select plan(30);

insert into auth.users (
  id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values
  ('00000000-0000-4000-8000-000000000201', 'authenticated', 'authenticated', 'beta-admin@example.invalid', '', now(), '{"provider":"email","providers":["email"]}', '{}', now(), now()),
  ('00000000-0000-4000-8000-000000000202', 'authenticated', 'authenticated', 'beta-organizer@example.invalid', '', now(), '{"provider":"email","providers":["email"]}', '{}', now(), now()),
  ('00000000-0000-4000-8000-000000000203', 'authenticated', 'authenticated', 'beta-traveler@example.invalid', '', now(), '{"provider":"email","providers":["email"]}', '{}', now(), now()),
  ('00000000-0000-4000-8000-000000000204', 'authenticated', 'authenticated', 'beta-agency@example.invalid', '', now(), '{"provider":"email","providers":["email"]}', '{}', now(), now())
on conflict (id) do nothing;

update public.profiles set role = 'ADMIN' where id = '00000000-0000-4000-8000-000000000201';
update public.profiles set role = 'TRAVEL_AGENT' where id = '00000000-0000-4000-8000-000000000202';
insert into public.organizer_applications (
  user_id, applicant_name, contact_email, organization_name, experience, status
) values (
  '00000000-0000-4000-8000-000000000202',
  'Beta Organizer',
  'beta-organizer@example.invalid',
  'Beta Organizer Group',
  'This fixture has enough experience for organizer publishing and moderation tests.',
  'APPROVED'
);
insert into public.trips (id, created_by, title, destination, status, visibility)
values (
  '00000000-0000-4000-8000-000000000205',
  '00000000-0000-4000-8000-000000000202',
  'Block test trip',
  'Test destination',
  'OPEN',
  'PUBLIC'
);
insert into public.trip_members (trip_id, user_id, role, status)
values (
  '00000000-0000-4000-8000-000000000205',
  '00000000-0000-4000-8000-000000000203',
  'MEMBER',
  'APPROVED'
);
insert into public.trip_messages (trip_id, sender_id, body)
values (
  '00000000-0000-4000-8000-000000000205',
  '00000000-0000-4000-8000-000000000202',
  'Test group message'
);
insert into public.agency_profiles (
  id, owner_user_id, legal_business_name, display_name, gstin, registered_address,
  representative_name, business_email, business_phone, terms_accepted_at, status
) values (
  '00000000-0000-4000-8000-000000000241',
  '00000000-0000-4000-8000-000000000204',
  'Beta Agency Private Limited',
  'Beta Travel',
  '27ABCDE1234F1Z5',
  '12 Example Business Road, Bengaluru, Karnataka',
  'Beta Representative',
  'agency@example.invalid',
  '+91 9876543210',
  now(),
  'PENDING'
);
insert into public.agency_representatives (agency_id, user_id, access_role)
values ('00000000-0000-4000-8000-000000000241', '00000000-0000-4000-8000-000000000204', 'OWNER');
insert into public.agency_applications (id, agency_id, submitted_by)
values (
  '00000000-0000-4000-8000-000000000242',
  '00000000-0000-4000-8000-000000000241',
  '00000000-0000-4000-8000-000000000204'
);

select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000203', true);
set local role authenticated;
select is(
  (select count(*)::integer from public.agency_profiles where id = '00000000-0000-4000-8000-000000000241'),
  0,
  'ordinary travelers cannot read private agency business profiles'
);
select is(
  (select count(*)::integer from public.agency_public_profiles where id = '00000000-0000-4000-8000-000000000241'),
  0,
  'pending agencies are not exposed as approved public profiles'
);
select throws_ok(
  $$insert into public.trips (created_by, publisher_agency_id, title, destination, status, visibility)
    values ('00000000-0000-4000-8000-000000000204', '00000000-0000-4000-8000-000000000241', 'Pending agency trip', 'Test destination', 'OPEN', 'PUBLIC')$$,
  '42501',
  'new row violates row-level security policy for table "trips"',
  'pending agencies cannot publish trips'
);
select throws_ok(
  $$update public.agency_profiles set status = 'APPROVED' where id = '00000000-0000-4000-8000-000000000241'$$,
  '42501',
  'permission denied for table agency_profiles',
  'ordinary users cannot grant themselves agency approval'
);
reset role;

select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000201', true);
set local role authenticated;
select lives_ok(
  $$select public.review_agency_application(
    '00000000-0000-4000-8000-000000000242', 'APPROVED', 'Manual business document review completed.', 2
  )$$,
  'an administrator can approve an agency and set its beta publication limit'
);
select is(
  (select count(*)::integer from public.admin_review_audit where review_type = 'AGENCY' and subject_id = '00000000-0000-4000-8000-000000000242'),
  1,
  'agency review decisions create an audit record'
);
reset role;

select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000204', true);
set local role authenticated;
select is(
  (select count(*)::integer from public.agency_profiles where id = '00000000-0000-4000-8000-000000000241'),
  1,
  'agency representatives can read their own private business profile'
);
select is(
  (select count(*)::integer from public.agency_public_profiles where id = '00000000-0000-4000-8000-000000000241'),
  1,
  'only approved public agency fields are exposed after approval'
);
select lives_ok(
  $$insert into public.trips (created_by, publisher_agency_id, title, destination, status, visibility)
    values (auth.uid(), '00000000-0000-4000-8000-000000000241', 'Agency draft', 'Test destination', 'DRAFT', 'PUBLIC')$$,
  'agency drafts do not consume beta publication allowance'
);
select is(
  (select published_count from public.get_agency_trip_allowance('00000000-0000-4000-8000-000000000241')),
  0,
  'the agency allowance reports no usage for drafts'
);
select lives_ok(
  $$insert into public.trips (created_by, publisher_agency_id, title, destination, status, visibility)
    values (auth.uid(), '00000000-0000-4000-8000-000000000241', 'Agency trip one', 'Test destination', 'OPEN', 'PUBLIC')$$,
  'an approved agency can publish within its beta allowance'
);
select lives_ok(
  $$insert into public.trips (created_by, publisher_agency_id, title, destination, status, visibility)
    values (auth.uid(), '00000000-0000-4000-8000-000000000241', 'Agency trip two', 'Test destination', 'OPEN', 'PUBLIC')$$,
  'agency representatives can use the configured second beta publication'
);
select throws_ok(
  $$insert into public.trips (created_by, publisher_agency_id, title, destination, status, visibility)
    values (auth.uid(), '00000000-0000-4000-8000-000000000241', 'Agency trip three', 'Test destination', 'OPEN', 'PUBLIC')$$,
  'P0001',
  'This agency has reached its beta publishing limit for the calendar year.',
  'an agency cannot publish beyond its configured limit'
);
select lives_ok(
  $$delete from public.trips where title = 'Agency trip one'$$,
  'an agency can remove a published trip'
);
select throws_ok(
  $$insert into public.trips (created_by, publisher_agency_id, title, destination, status, visibility)
    values (auth.uid(), '00000000-0000-4000-8000-000000000241', 'Agency replacement trip', 'Test destination', 'OPEN', 'PUBLIC')$$,
  'P0001',
  'This agency has reached its beta publishing limit for the calendar year.',
  'deleting an agency trip does not restore its beta allowance'
);
reset role;

select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000201', true);
set local role authenticated;
select lives_ok(
  $$select public.admin_set_organizer_status(
    (select id from public.organizer_applications where user_id = '00000000-0000-4000-8000-000000000202'),
    'SUSPEND',
    'Safety review requires temporary publishing suspension.'
  )$$,
  'administrators can suspend an organizer through the audited workflow'
);
reset role;

select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000202', true);
set local role authenticated;
select throws_ok(
  $$insert into public.trips (created_by, title, destination, status, visibility)
    values (auth.uid(), 'Suspended organizer trip', 'Test destination', 'OPEN', 'PUBLIC')$$,
  '42501',
  'new row violates row-level security policy for table "trips"',
  'suspended organizers cannot publish'
);
reset role;

select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000203', true);
set local role authenticated;
select lives_ok(
  $$select public.block_user('00000000-0000-4000-8000-000000000202')$$,
  'a traveler can block another user through the backend'
);
select is(
  (select count(*)::integer from public.public_profiles where id = '00000000-0000-4000-8000-000000000202'),
  0,
  'blocked users are removed from public traveler discovery'
);
select throws_ok(
  $$insert into public.travel_requests (sender_id, recipient_id, request_type)
    values (auth.uid(), '00000000-0000-4000-8000-000000000202', 'MATCH')$$,
  '42501',
  'new row violates row-level security policy for table "travel_requests"',
  'blocked users cannot receive connection requests'
);
select throws_ok(
  $$insert into public.trip_members (trip_id, user_id, role, status)
    select id, auth.uid(), 'MEMBER', 'PENDING' from public.trips where title = 'Block test trip'$$,
  '42501',
  'new row violates row-level security policy for table "trip_members"',
  'blocked users cannot request trips created by users who blocked them'
);
select is(
  (select count(*)::integer from public.my_blocked_users where id = '00000000-0000-4000-8000-000000000202'),
  1,
  'users can see their own blocked-user list'
);
select lives_ok(
  $$select public.unblock_user('00000000-0000-4000-8000-000000000202')$$,
  'a traveler can unblock a user through the backend'
);
reset role;

select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000201', true);
set local role authenticated;
select lives_ok(
  $$select public.admin_set_account_status(
    '00000000-0000-4000-8000-000000000203', 'SUSPENDED', 'Safety review requires temporary account suspension.'
  )$$,
  'administrators can suspend accounts through an audited backend action'
);
reset role;

select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000203', true);
set local role authenticated;
select is(public.is_active_account(), false, 'a suspended account is not marked active');
select is(
  (select count(*)::integer from public.public_profiles),
  0,
  'suspended accounts cannot discover traveler profiles'
);
select is(
  (select count(*)::integer from public.trips where id = '00000000-0000-4000-8000-000000000205'),
  0,
  'suspended accounts cannot read trips'
);
select is(
  (select count(*)::integer from public.trip_messages where trip_id = '00000000-0000-4000-8000-000000000205'),
  0,
  'suspended accounts cannot read existing group messages'
);
select throws_ok(
  $$insert into public.travel_requests (sender_id, recipient_id, request_type)
    values (auth.uid(), '00000000-0000-4000-8000-000000000202', 'MATCH')$$,
  '42501',
  'new row violates row-level security policy for table "travel_requests"',
  'suspended accounts cannot create connection requests'
);
reset role;

select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000201', true);
set local role authenticated;
select lives_ok(
  $$select public.admin_set_account_status(
    '00000000-0000-4000-8000-000000000203', 'ACTIVE', 'Account suspension review completed.'
  )$$,
  'administrators can reinstate suspended accounts'
);
reset role;

select * from finish();
rollback;
