# TripMates Architecture

## Application

The canonical user-facing app is a React 19, Vite 8, and TypeScript single-page application. Supabase Auth and Postgres are the persistence and identity path used by the app. The browser uses the Supabase anon key; authorization must therefore be enforced by Postgres row-level security and database constraints, not by client-side checks alone.

The app's primary data model and policies are defined in `supabase/schema.sql`. Incremental production changes belong in `supabase/migrations/`. The Prisma schema and Express server are a separate prototype path and are not the application's production data source.

## Authentication and authorization

- The frontend establishes identity from a validated Supabase Auth session and loads its public profile from Supabase.
- `USER`, `TRAVEL_AGENT`, and `ADMIN` are profile roles. Client-side route checks improve the UI but do not grant privileges.
- Verification status and privileged role changes are written through administrator-only database functions. The workflow migration prevents self-service changes to protected profile and review fields, records administrator decisions, and grants organizer role only when an application is approved.
- Signed-in users can submit organizer applications and identity evidence; administrators review both queues in the admin dashboard. Rejections require an applicant-visible note. Trip inserts require an approved organizer role in the database.
- Review access and trip membership/capacity rules are governed by RLS, storage policies, database functions, and triggers—not by client-side checks alone.
- The database migration is not automatically applied by the frontend build or deployment. Review, backup, apply, and post-migration verification are release prerequisites.
- The standalone `admin` application authenticates independently against the same Supabase project. Admin visibility is confirmed from the database, and admin reads/actions require RLS or narrowly scoped RPC authorization. The main app exposes its admin link only after a fresh Auth/profile check and a configured HTTPS admin URL.
- Admin profiles/trips reads, reason-required audited trip archival, self-review guards, and creator publication entitlements are prepared in `20261029_admin_and_creator_entitlements.sql`. Operational records and admin workflows are in `20261030_operational_workflows.sql`; customer refund requests and payment disputes are added by `20261031_customer_finance_actions.sql`. User refund requests require administrator processing and do not directly invoke Razorpay. The admin app does not receive a service-role key.
- Beta publishing is enforced transactionally in Postgres: approved individual organizers receive three publications per calendar year, and approved agencies use an admin-configured beta limit. Drafts do not consume allowance; immutable publication ledgers prevent trip deletion from restoring usage. Both paths require an active account and approved status. Future plan/subscription records are groundwork only; billing and payment collection remain disabled for beta.

## Product and data paths

- Trip discovery, trip memberships, profiles, and messaging use Supabase tables, views, and RLS.
- Trip creation persists the fields supported by the Supabase `trips` schema. Drafts are private to their owner until published.
- TripMates does not currently provide integrated bookings, payments, live weather, map routing, or automated identity verification. Organizer applications and identity evidence require manual administrator review.
- Agency applications and business evidence also require manual administrator review. Agency documents are held in a private bucket; administrators receive short-lived signed previews. User blocks are stored with RLS and RPC enforcement, hide users in discovery, and prevent new direct requests/messages and trip membership requests; existing shared-group access is not revoked by a block.
- Account suspension is enforced in RLS for discovery, trip reads, membership, requests, and direct/group messaging. It does not erase account data or existing memberships; access can be restored by an authorized administrator.
- Group expense splitting and payment reporting are not a payment provider, wallet, payout, or booking ledger. Users can submit support cases/replies, report profiles or trips, view the status of their reports, open creator-payment disputes, and request a refund review; administrators handle case decisions and any provider refund processing. Advisory risk signals are human-reviewed and never trigger automated restrictions; they are not a predictive fraud score.
- Identity documents are held in a private bucket, with time-limited signed previews for authorized admins. Define and approve retention/deletion, reviewer ownership, and appeal procedures before collecting real identity documents.

## Express/Prisma prototype

`server/index.js` is a separate legacy/prototype service with in-memory demo behavior and a Prisma model that is not the frontend's authoritative data path. In production mode, its `/api` feature endpoints and public upload serving are disabled; the health endpoint reports the service as disabled. Do not deploy it as a production API until authentication, authorization, persistence, uploads, rate limits, and operational controls are implemented and tested.

The `.env.example` file documents variable names only. `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY` configure the browser client. `VITE_API_URL`, `GEMINI_API_KEY`, `GEMINI_MODEL`, `PORT`, and `DATABASE_URL` relate to the prototype API/AI path. Never expose server secrets through a `VITE_` variable. The Google Maps client variable is not evidence that maps are integrated.
`VITE_ADMIN_APP_URL` configures the separate admin origin; it is a public URL and must use HTTPS outside local development. Supabase sessions are not transferred between origins.

## Validation

The app test command is scoped to the frontend library tests (`npm test`). Run `npx tsc --noEmit` and `npm run build` before release. A successful frontend build does not verify a Supabase migration, RLS policy, deployment configuration, or operational readiness.
