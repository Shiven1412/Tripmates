# MVP Release Readiness Checklist

## Release decision

**Current recommendation: NOT READY for production release.** The new agency/annual-entitlement migration is unapplied and has not been exercised against an isolated database. Billing and payment collection are explicitly disabled for beta. Privacy, reviewer operations, incident response, account-wide suspension behavior, and recovery controls still need staging/operational verification.

## Required before release

### Database and access control

- [ ] Take a verified, restorable backup of the target Supabase database and record the recovery procedure before applying migrations.
- [ ] Review all six migrations with the database owner. Confirm the target schema contains the expected tables, columns, RLS policies, Storage policies, and trigger prerequisites.
- [ ] Before applying the migrations, inspect existing `trips.max_members` values and correct null/out-of-range values. The new range constraint is `NOT VALID` to avoid silently rejecting a migration because of legacy rows; after remediation, validate `trips_max_members_check`.
- [ ] Apply `20261027_prevent_client_privilege_escalation.sql`, `20261028_organizer_verification_workflows.sql`, `20261029_admin_and_creator_entitlements.sql`, `20261030_operational_workflows.sql`, `20261031_customer_finance_actions.sql`, and `202612170001_beta_agencies_and_annual_entitlements.sql` in order to an isolated staging copy. Verify ordinary authenticated users cannot set roles, grant verification, create unauthorized trips, alter review decisions, or invoke moderation; approved organizers and agencies can publish only within their limits; and membership approval cannot exceed trip capacity.
- [ ] Submit an organizer application as a standard account; confirm the user can read only their application, pending/resubmission rules work, rejection notes appear to the applicant, and approval updates the profile role. Confirm unauthorized users cannot call review RPCs or write audit rows.
- [ ] Submit test identity documents in staging; confirm they are private, admins can create expiring signed previews, rejection notes are visible, approval updates the profile verification flag, and applicants cannot alter reviewer fields. Use synthetic documents only.
- [ ] Submit a synthetic agency application and business-registration document; verify pending/rejection/resubmission/approval states, the private `agency-verification` bucket, signed admin previews, and configured beta allowances. Ensure agency documents and tax identifiers are never public.
- [ ] Inventory existing policies on `profiles`, `identity_verifications`, `trips`, and `trip_members`; RLS policies are additive, so unexpected permissive policies must be removed or constrained.
- [ ] Verify owner membership is created exactly once, capacity counts include the organizer, and decreasing group size below approved membership is rejected.
- [ ] Perform a signed-in browser smoke test on staging, then apply the reviewed migration to production during an approved change window. Record results and rollback steps.

### Identity, moderation, and privacy

- [ ] Assign authorized administrators to review organizer applications and identity submissions; define service-level targets and an appeal/escalation path.
- [ ] Define identity-document retention/deletion, reviewer access, and appeal procedures before accepting real identity documents. Do not treat onboarding completion as identity verification.
- [ ] Complete privacy/legal review for profile visibility, messaging, user reports/blocks, data retention/deletion, support, abuse reports, and disputes. Define who can access reports and case notes, retention/deletion, appeals, and response SLAs.
- [ ] Test admin access with non-admin, admin, missing-profile, and expired-session accounts. Verify privileged actions are recorded and cannot be invoked through client-only role checks.
- [ ] Run `supabase test db` against staging, including `admin_workflows.test.sql`, `operational_workflows.test.sql`, and `beta_entitlements.test.sql`. Confirm RLS denials, audited decisions, calendar-year organizer and configurable agency limits, deleted-trip usage retention, suspension, block/unblock behavior, and document privacy.
- [ ] Separately verify two simultaneous publish transactions for the same creator serialize on the profile row and cannot both consume the free allowance.
- [ ] Confirm the creator publication ledger is not readable/writable by browser roles and that published-trip deletion cannot erase its ledger event.
- [ ] Keep checkout, payment collection, renewals, and refund execution disabled throughout the December beta. Billing flags must remain unset/false; plan records are inactive future groundwork only.

### Deployment and operations

- [ ] Configure only the required environment variables from `.env.example`. The frontend requires `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY`; the anon key is public and depends on correct RLS. Keep `GEMINI_API_KEY`, `DATABASE_URL`, and all Razorpay secrets server-side.
- [ ] Keep payment-provider secrets unconfigured and leave `CREATOR_BILLING_ENABLED`, `VITE_CREATOR_BILLING_ENABLED`, and `CREATOR_REFUNDS_ENABLED` unset/false throughout beta.
- [ ] Do not deploy `server/index.js` as a production API: its feature endpoints are intentionally disabled in production and the prototype is not the frontend's authoritative data store.
- [ ] Verify production origin/CSP, Supabase Auth redirect URLs, email confirmation, and password recovery in the deployed environment.
- [ ] Deploy the standalone admin app separately with only `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY`. Configure `VITE_ADMIN_APP_URL` in the main app after confirming the admin HTTPS origin. Confirm sign-in is performed independently on each origin; no query/fragment token transfer or shared privileged cookie is used.
- [ ] Keep the main-app embedded admin route until equivalent standalone access and database workflows pass staging end-to-end. Remove the embedded route only in a separately reviewed change after this gate passes.
- [ ] Configure the two added GitHub Actions workflows; confirm dependency review and secret scanning have run on the repository's actual GitHub host.
- [ ] Configure monitoring, alerting, rate limits, backup schedules, and a tested restore procedure. These controls have not been verified by this code review.
- [ ] Complete a staging QA run covering sign-up/sign-in/sign-out, protected routes, organizer application/resubmission/approval/rejection, identity submission/review, draft save/edit/publish, trip ownership, join requests, messaging, image upload, and failure/offline states.
- [ ] Verify product claims match shipped behavior. Integrated booking/payment, AI planning, weather forecasting, and map routing are not included in the trip-creation flow.

## Validation run during this work

- Main app: `npm test` — passed (7 tests); `npx tsc --noEmit` — passed;
  `npm run build` — passed with existing Vite config-loader, large-chunk, and
  ineffective dynamic-import warnings.
- Admin app: `npm run test` — passed (1 test); `npm run typecheck` — passed;
  `npm run build` — passed.
- `git diff --check` — passed in both repositories (Git emitted line-ending
  normalization warnings).
- The migration test files declare 25 and 30 assertions respectively. SQL
  migration execution and pgTAP integration testing were not run because
  Supabase CLI, `psql`, and an isolated staging database were unavailable.
- No lint script exists in either app's package scripts. `npm audit` and
  Edge Function/provider integration tests were not run during this work.
