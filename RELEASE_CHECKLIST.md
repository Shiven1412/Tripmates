# MVP Release Readiness Checklist

## Release decision

**Current recommendation: NOT READY for production release.** Frontend build, TypeScript checking, and focused unit tests pass, but the Supabase migration is unapplied and has not been exercised against a disposable database. Organizer approval, verification review, privacy, incident response, and recovery controls also need operational verification.

## Required before release

### Database and access control

- [ ] Take a verified, restorable backup of the target Supabase database and record the recovery procedure before applying migrations.
- [ ] Review `supabase/migrations/20261027_prevent_client_privilege_escalation.sql` with the database owner. Confirm the target schema contains the expected tables, columns, RLS policies, and trigger prerequisites.
- [ ] Before applying the migration, inspect existing `trips.max_members` values and correct null/out-of-range values. The new range constraint is `NOT VALID` to avoid silently rejecting a migration because of legacy rows; after remediation, validate `trips_max_members_check`.
- [ ] Apply the migration first to an isolated staging copy. Verify ordinary authenticated users cannot set roles, grant verification, create trips, or alter review decisions; approved organizers can create/edit trips; and membership approval cannot exceed trip capacity.
- [ ] Inventory existing policies on `profiles`, `identity_verifications`, `trips`, and `trip_members`; RLS policies are additive, so unexpected permissive policies must be removed or constrained.
- [ ] Verify owner membership is created exactly once, capacity counts include the organizer, and decreasing group size below approved membership is rejected.
- [ ] Perform a signed-in browser smoke test on staging, then apply the reviewed migration to production during an approved change window. Record results and rollback steps.

### Identity, moderation, and privacy

- [ ] Define and operate a trusted organizer-approval process. Until a complete in-app workflow exists, role assignment must be limited to a documented, audited administrator process.
- [ ] Define identity-verification review ownership, retention, access, and appeal procedures before accepting identity documents. Do not treat onboarding completion as identity verification.
- [ ] Complete privacy/legal review for profile visibility, messaging, user reports/blocks, data retention/deletion, and user support. The current report/block and complete audit-trail workflows are not verified.
- [ ] Test admin access with non-admin, admin, missing-profile, and expired-session accounts. Verify privileged actions are recorded and cannot be invoked through client-only role checks.

### Deployment and operations

- [ ] Configure only the required environment variables from `.env.example`. The frontend requires `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY`; the anon key is public and depends on correct RLS. Keep `GEMINI_API_KEY` and `DATABASE_URL` server-side.
- [ ] Do not deploy `server/index.js` as a production API: its feature endpoints are intentionally disabled in production and the prototype is not the frontend's authoritative data store.
- [ ] Verify production origin/CSP, Supabase Auth redirect URLs, email confirmation, and password recovery in the deployed environment.
- [ ] Configure monitoring, alerting, rate limits, backup schedules, and a tested restore procedure. These controls have not been verified by this code review.
- [ ] Complete a staging QA run covering sign-up/sign-in/sign-out, protected routes, draft save/edit/publish, trip ownership, join requests, organizer approval, messaging, image upload, and failure/offline states.
- [ ] Verify product claims match shipped behavior. Integrated booking/payment, AI planning, weather forecasting, and map routing are not included in the trip-creation flow.

## Validation run during this work

- `npm test` — passed (7 tests).
- `npx tsc --noEmit` — passed.
- `npm run build` — passed; Vite reports an existing large-chunk warning and an ineffective dynamic-import warning.
- `git diff --check` — passed.
- Database migration execution/integration testing — not run; no isolated Supabase/Postgres target was available.
