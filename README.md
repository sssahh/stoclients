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

- `pnpm tenant:create <slug> "Studio name"` — create `tenants/<slug>/config.json`, a `photos/` folder, and tenant-specific PWA manifest/icon.
- Edit `config.json`. Set `heroImage` and each `workPhotos[].src` to a relative path such as `photos/hero.jpg` to upload local files automatically.
- Put image files in `tenants/<slug>/photos/` (JPEG, PNG, WebP or AVIF; max 8 MB each).
- `pnpm tenant:validate <slug>` — validate required settings.
- `pnpm tenant:publish <slug>` — upload local photos to Supabase Storage and sync the config, services, boxes and opening hours.
- Commit and push the generated `tenants/<slug>/` and `public/studios/<slug>/` files to GitHub so Vercel deploys the tenant PWA manifest/icon.
- `pnpm tenant:check-link https://your-domain/s/<slug>/` — verify the public URL responds.

New studios use `/s/<slug>/`. The current sample tenant is `demo`.

## Owner access

The owner dashboard is available at `/admin/<slug>`. Create the owner account in Supabase Authentication → Users, then run `supabase/link-owner.sql` in the SQL Editor after replacing the placeholder email. The account must be linked through `public.tenant_members`; never grant tenant membership based only on client-supplied metadata.

## Included workflows

Public booking, availability lookup, booking cancellation, owner dashboard, booking status management, rescheduling, manual booking, services, bay management, opening hours, studio settings, photo uploads, payments, refunds, calendar export and PWA installation. AI assistant is intentionally excluded.

## Deployment

Vercel: install `pnpm install`, build `pnpm build`, output `dist`. Set only `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY` in the Vercel client build environment.

## Security notes

RLS is enabled on public tenant tables. Booking writes go through Edge Functions. Database exclusion constraint prevents overlapping active bookings per bay, and idempotency keys prevent duplicate submissions. Studio media uses a public-read bucket with authenticated tenant-scoped upload/update/delete policies.
