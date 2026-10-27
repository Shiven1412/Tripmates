# TripMates Architecture

## Application

The canonical user-facing app is a React 19, Vite 8, and TypeScript single-page application. Supabase Auth and Postgres are the persistence and identity path used by the app. The browser uses the Supabase anon key; authorization must therefore be enforced by Postgres row-level security and database constraints, not by client-side checks alone.

The app's primary data model and policies are defined in `supabase/schema.sql`. Incremental production changes belong in `supabase/migrations/`. The Prisma schema and Express server are a separate prototype path and are not the application's production data source.

## Authentication and authorization

- The frontend establishes identity from a validated Supabase Auth session and loads its public profile from Supabase.
- `USER`, `TRAVEL_AGENT`, and `ADMIN` are profile roles. Client-side route checks improve the UI but do not grant privileges.
- Verification status and privileged role changes must be written by a trusted server-side process. The prepared migration prevents self-service changes to protected profile and verification-review fields.
- Trip inserts require an approved organizer role in the database. Trip updates and membership/capacity rules are additionally governed by RLS and database triggers.
- The database migration is not automatically applied by the frontend build or deployment. Review, backup, apply, and post-migration verification are release prerequisites.

## Product and data paths

- Trip discovery, trip memberships, profiles, and messaging use Supabase tables, views, and RLS.
- Trip creation persists the fields supported by the Supabase `trips` schema. Drafts are private to their owner until published.
- TripMates does not currently provide integrated bookings, payments, live weather, map routing, a user-facing organizer approval workflow, or a complete verification-review workflow.
- Verification storage and administrative review require a privacy and access-control review before real identity documents are collected.

## Express/Prisma prototype

`server/index.js` is a separate legacy/prototype service with in-memory demo behavior and a Prisma model that is not the frontend's authoritative data path. In production mode, its `/api` feature endpoints and public upload serving are disabled; the health endpoint reports the service as disabled. Do not deploy it as a production API until authentication, authorization, persistence, uploads, rate limits, and operational controls are implemented and tested.

The `.env.example` file documents variable names only. `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY` configure the browser client. `VITE_API_URL`, `GEMINI_API_KEY`, `GEMINI_MODEL`, `PORT`, and `DATABASE_URL` relate to the prototype API/AI path. Never expose server secrets through a `VITE_` variable. The Google Maps client variable is not evidence that maps are integrated.

## Validation

The app test command is scoped to the frontend library tests (`npm test`). Run `npx tsc --noEmit` and `npm run build` before release. A successful frontend build does not verify a Supabase migration, RLS policy, deployment configuration, or operational readiness.
