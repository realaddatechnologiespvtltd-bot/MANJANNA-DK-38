# Smart Household Service & Tracking System

A React + TypeScript + Tailwind + Supabase application for 10-booth household service tracking.

## What's included

- Admin and volunteer sign-in using Supabase Auth.
- Role-aware navigation and booth-scoped household access (enforced by PostgreSQL RLS, not just the UI).
- Household dashboard, status metrics, booth performance, search and filters.
- Excel/CSV import and Excel export.
- Household QR generation and mobile camera scanning.
- Single-use opaque QR tokens: only token hashes are stored in the database; database RPC checks expiry, single use, assigned booth and authentication before marking a visit complete.
- Visit and QR audit events, household Realtime subscription.
- Responsive desktop and mobile layouts.
- Demo mode with sample records so the UI can be explored before connecting a backend.

## Run locally

1. Install Node.js 20+.
2. `npm install`
3. Copy `.env.example` to `.env` and set your Supabase project URL and anon key.
4. In Supabase SQL Editor, run `supabase/migration.sql`.
5. Create the first user in Supabase Authentication. Promote that account using the commented SQL at the bottom of the migration (`role='master_admin'`).
6. Create volunteer users in Authentication. New users default to the volunteer role. Assign each volunteer to their booth(s) with the SQL example at the bottom of the migration.
7. `npm run dev`.

Without `.env` values, the app opens in clearly labelled demo mode. Demo records are in-memory only and reset on refresh. Supabase mode uses persistent PostgreSQL records.

## Excel format

The import accepts `.xlsx`, `.xls`, and `.csv`. Required columns: `head_name`, `address`. Optional: `household_code`, `phone`, `booth_number`. If no household code is supplied, one is generated. Booth numbers must match 1–10.

## Important production setup

- Use HTTPS for camera access outside localhost.
- Restrict Supabase Auth signup/invites to administrators; do not expose public volunteer registration.
- Promote only trusted accounts to `master_admin`.
- Assign booth access using `volunteer_booths`; volunteers cannot query other booths because of RLS.
- Configure Supabase backups, Auth email delivery, and project-level rate limits.
- QR codes are single-use and long-lived by default. Reissue a QR if a household's code is compromised. Consider a shorter expiry or rotation policy for your deployment.
- The current front-end includes a compact starter set of admin pages. Volunteer assignment editing, detailed performance rankings, evidence/photo upload, and advanced report filters are natural next modules; the schema includes the core visit and audit records.

## Security note

Never put a Supabase service-role key in the browser. The frontend uses only the public anon key; access is controlled by RLS and security-definer RPCs. Have your database/security administrator review the migration before production deployment.
