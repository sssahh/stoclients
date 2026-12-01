# STOCLIENTS

Multi-tenant booking app for auto-service and detailing studios.

## Local development

```bash
corepack enable
pnpm install
cp .env.example .env.local
pnpm dev
```

Set `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY` for the browser app. Keep `SUPABASE_SERVICE_ROLE_KEY` only in a local private `.env.local` file for the tenant publishing script. Never use a `VITE_` prefix for privileged keys.

## Tenant workflow

- `pnpm tenant:create <slug> "Studio name"` — create `tenants/<slug>/config.json` from the template.
- Edit the studio config and add its image files to that tenant folder.
- `pnpm tenant:validate <slug>` — validate required settings.
- `pnpm tenant:publish <slug>` — sync the config, services, boxes and opening hours to Supabase.
- `pnpm tenant:check-link https://your-domain/s/<slug>/` — verify the public URL responds.

New studios use `/s/<slug>/`. The current sample tenant is `demo`.

## Owner access

The owner dashboard is available at `/admin/<slug>`. Owner accounts are created in Supabase Auth and then linked to a tenant through `public.tenant_members`. Never grant tenant membership based only on client-supplied metadata.

## Included workflows

Public booking, availability lookup, booking cancellation endpoint, owner dashboard, booking status management, rescheduling, manual booking, services, bay management, opening hours, studio settings, photo uploads, payments and refunds. AI assistant is intentionally excluded.

## Deployment

Vercel: install `pnpm install`, build `pnpm build`, output `dist`. Set only `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY` in the Vercel client build environment.

## Security notes

RLS is enabled on public tenant tables. Booking writes go through Edge Functions. Database exclusion constraint prevents overlapping active bookings per bay, and idempotency keys prevent duplicate submissions. Studio media uses a public-read bucket with authenticated tenant-scoped upload/update/delete policies.
