begin;

select plan(21);

insert into auth.users (
  id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values
  ('00000000-0000-4000-8000-000000000101', 'authenticated', 'authenticated', 'ops-admin@example.invalid', '', now(), '{"provider":"email","providers":["email"]}', '{}', now(), now()),
  ('00000000-0000-4000-8000-000000000102', 'authenticated', 'authenticated', 'ops-customer@example.invalid', '', now(), '{"provider":"email","providers":["email"]}', '{}', now(), now()),
  ('00000000-0000-4000-8000-000000000103', 'authenticated', 'authenticated', 'ops-other@example.invalid', '', now(), '{"provider":"email","providers":["email"]}', '{}', now(), now())
on conflict (id) do nothing;

update public.profiles set role = 'ADMIN' where id = '00000000-0000-4000-8000-000000000101';
update public.profiles set role = 'TRAVEL_AGENT' where id = '00000000-0000-4000-8000-000000000102';
insert into public.support_cases (customer_id, category, subject, description)
values ('00000000-0000-4000-8000-000000000103', 'OTHER', 'Other user case', 'This case belongs to another account.');

insert into public.creator_payment_orders (
  creator_id, plan_id, amount_paise, duration_days_snapshot, publication_limit_snapshot,
  currency, status, razorpay_order_id, razorpay_payment_id
)
select '00000000-0000-4000-8000-000000000103', id, 10000, 30, 1, 'INR', 'PAID', 'order_ops_fixture', 'pay_ops_fixture'
from public.creator_subscription_plans where plan_code = 'FREE';
insert into public.creator_payment_orders (
  creator_id, plan_id, amount_paise, duration_days_snapshot, publication_limit_snapshot,
  currency, status, razorpay_order_id, razorpay_payment_id
)
select '00000000-0000-4000-8000-000000000102', id, 10000, 30, 1, 'INR', 'PAID', 'order_customer_fixture', 'pay_customer_fixture'
from public.creator_subscription_plans where plan_code = 'FREE';

select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000102', true);
set local role authenticated;
select set_config(
  'app.test_support_case_id',
  public.submit_support_case('ACCOUNT', 'Account access issue', 'I need help signing into my account.')::text,
  true
);
select is(
  (select status from public.support_cases where id = current_setting('app.test_support_case_id')::uuid),
  'OPEN',
  'customer support submission creates an open case'
);
select lives_ok(
  format(
    'select public.reply_to_support_case(%L::uuid, %L)',
    current_setting('app.test_support_case_id'), 'Additional customer details.'
  ),
  'customers can reply to their own open support cases'
);
select is(
  (select count(*)::integer from public.support_cases where customer_id = '00000000-0000-4000-8000-000000000103'),
  0,
  'customers cannot read other customers support cases'
);
select set_config(
  'app.test_abuse_report_id',
  public.submit_abuse_report(
    '00000000-0000-4000-8000-000000000103', null, 'HARASSMENT',
    'This report contains a sufficiently detailed description.'
  )::text,
  true
);
select is(
  (select count(*)::integer from public.platform_risk_signals where related_report_id = current_setting('app.test_abuse_report_id')::uuid and source = 'ABUSE_REPORT'),
  1,
  'submitting an abuse report creates a low-severity advisory signal'
);
select is(
  (select count(*)::integer from public.creator_payment_orders where razorpay_order_id = 'order_ops_fixture'),
  0,
  'customers cannot read another creators payment records'
);
select throws_ok(
  format(
    'select public.admin_update_support_case(%L::uuid, %L, %L, null, null, %L)',
    current_setting('app.test_support_case_id'), 'IN_PROGRESS', 'HIGH', 'attempted unauthorized update'
  ),
  '42501',
  'Only platform administrators can update support cases.',
  'customers cannot update support case decisions'
);
select throws_ok(
  format(
    'select public.admin_request_creator_refund((select id from public.creator_payment_orders where razorpay_order_id = %L), 500, %L)',
    'order_ops_fixture', 'unauthorized refund'
  ),
  '42501',
  'Only platform administrators can request creator refunds.',
  'customers cannot request a provider refund'
);
select set_config(
  'app.test_customer_refund_id',
  public.request_creator_refund(
    (select id from public.creator_payment_orders where razorpay_order_id = 'order_customer_fixture'),
    1000, 'Request review for an unused creator plan.'
  )::text,
  true
);
select is(
  (select status from public.creator_refund_requests where id = current_setting('app.test_customer_refund_id')::uuid),
  'REQUESTED',
  'customer refund request is queued for admin review without provider processing'
);
select throws_ok(
  format(
    'select public.request_creator_refund((select id from public.creator_payment_orders where razorpay_order_id = %L), 9001, %L)',
    'order_customer_fixture', 'request exceeds remaining value'
  ),
  '22023',
  'Requested refund exceeds the remaining captured amount.',
  'customer refund requests cannot exceed the remaining captured value'
);
select throws_ok(
  format(
    'select public.request_creator_refund((select id from public.creator_payment_orders where razorpay_order_id = %L), 100, %L)',
    'order_ops_fixture', 'request another creators payment'
  ),
  'P0002',
  'Only your captured creator payments can be submitted for refund review.',
  'customers cannot request refunds for another creators payment'
);
select set_config(
  'app.test_customer_dispute_id',
  public.submit_creator_payment_dispute(
    (select id from public.creator_payment_orders where razorpay_order_id = 'order_customer_fixture'),
    'DUPLICATE', 'The creator payment appears to have been captured twice.'
  )::text,
  true
);
select is(
  (select count(*)::integer from public.platform_disputes where id = current_setting('app.test_customer_dispute_id')::uuid and opened_by = '00000000-0000-4000-8000-000000000102'),
  1,
  'customers can open disputes only on their own payment orders'
);
select is(
  (select count(*)::integer from public.platform_risk_signals where related_dispute_id = current_setting('app.test_customer_dispute_id')::uuid and source = 'PAYMENT_DISPUTE'),
  1,
  'customer payment disputes create advisory review signals'
);
reset role;

select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000101', true);
set local role authenticated;
select lives_ok(
  format(
    'select public.admin_update_support_case(%L::uuid, %L, %L, null, %L, %L)',
    current_setting('app.test_support_case_id'), 'IN_PROGRESS', 'HIGH', 'We are investigating this case.', 'Triage and respond to customer'
  ),
  'admins can update support case status through the audited workflow'
);
select is(
  (select count(*)::integer from public.admin_workflow_audit where workflow = 'SUPPORT' and target_id = current_setting('app.test_support_case_id')::uuid),
  1,
  'support case updates are audited'
);
select lives_ok(
  format(
    'select public.admin_review_abuse_report(%L::uuid, %L, %L, %L, %L)',
    current_setting('app.test_abuse_report_id'), 'INVESTIGATING', 'MEDIUM', 'Reviewing the reported content.', 'Initial human review'
  ),
  'admins can review abuse reports'
);
select is(
  (select count(*)::integer from public.admin_workflow_audit where workflow = 'ABUSE' and target_id = current_setting('app.test_abuse_report_id')::uuid),
  1,
  'abuse decisions are audited'
);
select set_config(
  'app.test_dispute_id',
  public.admin_create_dispute(
    'OTHER', 'case-fixture-1', null, '00000000-0000-4000-8000-000000000102',
    '00000000-0000-4000-8000-000000000103', null, null, 'OTHER',
    'A sufficiently detailed test dispute description.', 'Record external dispute for review'
  )::text,
  true
);
select is(
  (select count(*)::integer from public.platform_risk_signals where related_dispute_id = current_setting('app.test_dispute_id')::uuid and source = 'PAYMENT_DISPUTE'),
  1,
  'recording a dispute creates an advisory signal'
);
select set_config(
  'app.test_manual_signal_id',
  public.admin_create_risk_signal(
    '00000000-0000-4000-8000-000000000102', 'MANUAL_REVIEW', 'LOW',
    'A human-entered advisory signal.', 'Record a test-only signal'
  )::text,
  true
);
select lives_ok(
  format(
    'select public.admin_review_risk_signal(%L::uuid, %L, %L)',
    current_setting('app.test_manual_signal_id'), 'REVIEWED', 'Reviewed; no account action taken.'
  ),
  'admins can review advisory risk signals without automated enforcement'
);
select is(
  (select status from public.platform_risk_signals where id = current_setting('app.test_manual_signal_id')::uuid),
  'REVIEWED',
  'risk signal review status is persisted'
);
select is(
  (select count(*)::integer from public.admin_workflow_audit where workflow = 'RISK' and target_id = current_setting('app.test_manual_signal_id')::uuid),
  2,
  'risk signal creation and review are audited'
);
select throws_ok(
  format(
    'select public.admin_request_creator_refund((select id from public.creator_payment_orders where razorpay_order_id = %L), 10001, %L)',
    'order_ops_fixture', 'amount exceeds captured amount'
  ),
  '22023',
  'Refund exceeds the remaining captured amount.',
  'refund requests cannot exceed the remaining captured payment'
);
reset role;

select * from finish();
rollback;
