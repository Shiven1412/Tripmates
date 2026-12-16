# TripMates User Application

The canonical traveler-facing React/Vite application. Supabase Auth and
PostgreSQL are the source of truth; browser permissions are constrained by
RLS, database triggers, and RPCs. The separate `admin` repository uses the
same Supabase project and has its own deployment and authentication origin.

## Local development

Requirements: Node.js 22 and npm.

```powershell
Copy-Item .env.example .env.local
# Set VITE_SUPABASE_URL and VITE_SUPABASE_ANON_KEY for a development project.
npm ci
npm run start
```

Useful checks:

```powershell
npm test
npx tsc --noEmit
npm run build
npm run preview
```

`VITE_SUPABASE_URL`, `VITE_SUPABASE_ANON_KEY`, `VITE_ADMIN_APP_URL`,
`VITE_GOOGLE_MAPS_API_KEY`, and `VITE_API_URL` are browser-build configuration
when referenced by `VITE_` variables. The Supabase anon key is public; enforce
all access in the database. `GEMINI_API_KEY` and `DATABASE_URL` are
server-only and must never be exposed as `VITE_` variables.

## Supabase setup

[`supabase/schema.sql`](./supabase/schema.sql) is the baseline schema; the
deployed schema is that baseline plus the ordered migrations in
`supabase/migrations/`. Apply migrations only after a backup and isolated
staging verification. The existing Express/Prisma service is a prototype, not
the app's primary data source.

Admin, creator, and beta entitlement migrations are ordered:

1. `supabase/migrations/20261027_prevent_client_privilege_escalation.sql`
2. `supabase/migrations/20261028_organizer_verification_workflows.sql`
3. `supabase/migrations/20261029_admin_and_creator_entitlements.sql`
4. `supabase/migrations/20261030_operational_workflows.sql`
5. `supabase/migrations/20261031_customer_finance_actions.sql`
6. `supabase/migrations/202612170001_beta_agencies_and_annual_entitlements.sql`

Use `supabase test db` on a disposable/staging database to run
`supabase/tests/admin_workflows.test.sql` and
`supabase/tests/operational_workflows.test.sql` plus
`supabase/tests/beta_entitlements.test.sql`. Do not run these migrations or
tests against production without owner approval and a recovery plan.

The operational migration adds customer support cases, user-submitted abuse
reports, dispute records, advisory risk signals, creator finance records, and
audited admin workflows. Payment-provider code remains in the repository, but
checkout, payment verification, webhook entitlement processing, and refund
execution are disabled for beta. Do not configure provider secrets or set
`CREATOR_BILLING_ENABLED`, `VITE_CREATOR_BILLING_ENABLED`, or
`CREATOR_REFUNDS_ENABLED` to `true`. Travelers can report a profile from the
TripMates directory or report a trip from its details, then review the status
in Safety.

## Deployment

`vercel.json` provides SPA rewrites and security headers. Configure the actual
Vercel project and HTTPS hostname with the deployment owner. Set
`VITE_ADMIN_APP_URL` to the standalone admin HTTPS origin only after it has
been deployed. Configure exact Supabase Auth redirect/OAuth callback URLs for
both apps. Sessions are established independently on each origin; no auth
tokens are passed through URL parameters.

The admin application setup and deployment steps are in
[`../admin/README.md`](../admin/README.md) and
[`../admin/docs/DEPLOYMENT_RUNBOOK.md`](../admin/docs/DEPLOYMENT_RUNBOOK.md).
The main release checklist remains in [`RELEASE_CHECKLIST.md`](./RELEASE_CHECKLIST.md).

The beta migration adds manual agency review, private business-document
storage, configurable agency beta allowances, calendar-year organizer limits,
and user blocking enforced for discovery and direct requests. Checkout and
payment collection remain disabled for the beta; do not enable billing flags.
