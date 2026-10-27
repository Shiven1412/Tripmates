# TripMates Prototype API

This Express/Prisma service is a development prototype, not the production backend for the frontend. The frontend's authoritative auth and data path is Supabase.

## Local development

Run `npm run dev:server` from the application root. The server listens on port 4000 by default. Local endpoints may use in-memory demo data when a database is not configured; do not treat that data as durable or production-safe.

The server reads `PORT`, `DATABASE_URL`, `GEMINI_API_KEY`, and `GEMINI_MODEL` from the server environment. Keep secrets server-side and never expose them through `VITE_` variables.

## Production behavior

When `NODE_ENV=production`, the service disables non-health `/api` endpoints and does not expose the local uploads directory. `/api/health` reports `disabled-for-production`; this is deliberate and does not mean the service is ready to serve production traffic.

Do not deploy or enable the prototype endpoints until they have real user authentication and authorization, durable persistence, upload security, request limits, and integration tests. The browser's `VITE_API_URL` configuration does not make the API production-ready.
