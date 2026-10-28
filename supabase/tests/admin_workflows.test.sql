begin;

select plan(21);

insert into auth.users (
  id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values
  ('00000000-0000-4000-8000-000000000001', 'authenticated', 'authenticated', 'admin-fixture@example.invalid', '', now(), '{"provider":"email","providers":["email"]}', '{}', now(), now()),
  ('00000000-0000-4000-8000-000000000002', 'authenticated', 'authenticated', 'organizer-fixture@example.invalid', '', now(), '{"provider":"email","providers":["email"]}', '{}', now(), now()),
  ('00000000-0000-4000-8000-000000000003', 'authenticated', 'authenticated', 'member-fixture@example.invalid', '', now(), '{"provider":"email","providers":["email"]}', '{}', now(), now())
on conflict (id) do nothing;

update public.profiles set role = 'ADMIN' where id = '00000000-0000-4000-8000-000000000001';
update public.profiles set role = 'TRAVEL_AGENT' where id = '00000000-0000-4000-8000-000000000002';
insert into public.creator_subscription_plans (
  id, plan_code, name, price_amount, currency, duration_days, publication_limit, active
) values (
  '00000000-0000-4000-8000-000000000031', 'TEST_PAID', 'Test paid plan', 100, 'INR', 30, null, true
);

insert into public.trips (id, created_by, title, destination, status, visibility)
values (
  '00000000-0000-4000-8000-000000000011',
  '00000000-0000-4000-8000-000000000002',
  'Fixture trip for admin tests',
  'Test destination',
  'DRAFT',
  'PRIVATE'
);

insert into public.identity_verifications (
  id, user_id, legal_name, aadhaar_last4, aadhaar_image_path, selfie_image_path, status
) values (
  '00000000-0000-4000-8000-000000000021',
  '00000000-0000-4000-8000-000000000001',
  'Admin Fixture',
  '1234',
  'fixture/admin-document.pdf',
  'fixture/admin-selfie.jpg',
  'PENDING'
);
insert into public.identity_verifications (
  id, user_id, legal_name, aadhaar_last4, aadhaar_image_path, selfie_image_path, status
) values (
  '00000000-0000-4000-8000-000000000022',
  '00000000-0000-4000-8000-000000000003',
  'Member Fixture',
  '5678',
  'fixture/member-document.pdf',
  'fixture/member-selfie.jpg',
  'PENDING'
);

select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000003', true);
set local role authenticated;
select is(
  (select count(*)::integer from public.profiles where id in ('00000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-000000000002')),
  0,
  'ordinary users cannot read other profiles'
);
select is(
  (select count(*)::integer from public.trips where id = '00000000-0000-4000-8000-000000000011'),
  0,
  'ordinary users cannot read private trips they do not belong to'
);
select throws_ok(
  $$select public.moderate_trip('00000000-0000-4000-8000-000000000011', 'ARCHIVE', 'test moderation reason')$$,
  '42501',
  'Only platform administrators can moderate trips.',
  'ordinary users cannot invoke trip moderation'
);
select throws_ok(
  $$update public.profiles set role = 'ADMIN' where id = auth.uid()$$,
  '42501',
  'Privileged profile fields can only be changed by an authorized server process.',
  'ordinary users cannot grant themselves an administrator role'
);
select throws_ok(
  $$update public.identity_verifications set status = 'APPROVED' where user_id = auth.uid()$$,
  '42501',
  'Only an authorized reviewer can change verification decisions or review notes.',
  'applicants cannot approve their own identity submission directly'
);
reset role;

select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000001', true);
set local role authenticated;
select is(
  (select count(*)::integer from public.profiles where id in ('00000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-000000000002')),
  2,
  'admins can read profiles needed for moderation'
);
select is(
  (select count(*)::integer from public.trips where id = '00000000-0000-4000-8000-000000000011'),
  1,
  'admins can read private trip records'
);
select throws_ok(
  $$select public.review_identity_verification('00000000-0000-4000-8000-000000000021', 'APPROVED', null)$$,
  '42501',
  'Administrators cannot approve their own identity verification.',
  'an admin cannot approve their own identity verification'
);
select lives_ok(
  $$select public.moderate_trip('00000000-0000-4000-8000-000000000011', 'ARCHIVE', 'documented fixture moderation reason')$$,
  'authorized admins can archive trips through the audited RPC'
);
select is(
  (select count(*)::integer from public.admin_action_audit where target_id = '00000000-0000-4000-8000-000000000011'),
  1,
  'trip moderation creates an audit record'
);
reset role;

select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000002', true);
set local role authenticated;
select lives_ok(
  $$insert into public.trips (id, created_by, title, destination, status, visibility)
    values ('00000000-0000-4000-8000-000000000012', auth.uid(), 'Draft allowance test', 'Test destination', 'DRAFT', 'PUBLIC')$$,
  'draft creation does not consume a free publication'
);
select lives_ok(
  $$update public.trips set title = 'Edited draft' where id = '00000000-0000-4000-8000-000000000012'$$,
  'draft editing does not consume a free publication'
);
select lives_ok(
  $$update public.trips set status = 'OPEN' where id = '00000000-0000-4000-8000-000000000012'$$,
  'a free creator can publish one trip'
);
reset role;
select is(
  (select count(*)::integer from public.creator_publication_ledger where creator_id = auth.uid() and subscription_id is null),
  1,
  'the publication is recorded in the ledger'
);
set local role authenticated;
select throws_ok(
  $$insert into public.trips (id, created_by, title, destination, status, visibility)
    values ('00000000-0000-4000-8000-000000000013', auth.uid(), 'Second public trip', 'Test destination', 'OPEN', 'PUBLIC')$$,
  'P0001',
  'Free creators may publish one trip in a rolling 12-month period. Drafts and edits do not use this allowance.',
  'a second free publication is denied'
);
select lives_ok(
  $$update public.trips set status = 'ARCHIVED' where id = '00000000-0000-4000-8000-000000000012'$$,
  'archiving a published trip preserves its ledger event'
);
select throws_ok(
  $$update public.trips set status = 'OPEN' where id = '00000000-0000-4000-8000-000000000012'$$,
  'P0001',
  'Free creators may publish one trip in a rolling 12-month period. Drafts and edits do not use this allowance.',
  'archiving and republishing cannot bypass the allowance'
);
reset role;

update public.creator_publication_ledger
set published_at = now() - interval '13 months'
where creator_id = '00000000-0000-4000-8000-000000000002'
  and subscription_id is null;
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000002', true);
set local role authenticated;
select lives_ok(
  $$insert into public.trips (id, created_by, title, destination, status, visibility)
    values ('00000000-0000-4000-8000-000000000014', auth.uid(), 'Rolling window trip', 'Test destination', 'OPEN', 'PUBLIC')$$,
  'a free publication becomes available after the rolling 12-month window'
);
reset role;

insert into public.creator_subscriptions (
  id, creator_id, plan_id, status, starts_at, expires_at
) values (
  '00000000-0000-4000-8000-000000000032',
  '00000000-0000-4000-8000-000000000002',
  '00000000-0000-4000-8000-000000000031',
  'ACTIVE',
  now() - interval '1 day',
  now() + interval '30 days'
);
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000002', true);
set local role authenticated;
select lives_ok(
  $$insert into public.trips (id, created_by, title, destination, status, visibility)
    values ('00000000-0000-4000-8000-000000000015', auth.uid(), 'Paid publication one', 'Test destination', 'OPEN', 'PUBLIC')$$,
  'active paid subscription allows a publication'
);
select lives_ok(
  $$insert into public.trips (id, created_by, title, destination, status, visibility)
    values ('00000000-0000-4000-8000-000000000016', auth.uid(), 'Paid publication two', 'Test destination', 'OPEN', 'PUBLIC')$$,
  'active unlimited plan permits multiple publications'
);
reset role;
select is(
  (select count(*)::integer from public.creator_publication_ledger where subscription_id = '00000000-0000-4000-8000-000000000032'),
  2,
  'paid publications are tied to the active subscription'
);

select * from finish();
rollback;
