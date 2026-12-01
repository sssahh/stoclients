# STOCLIENTS
Multi-tenant booking app baseline for detailing studios.

## Local run
```bash
corepack enable
pnpm install
cp .env.example .env.local
pnpm dev
```
Set VITE_SUPABASE_URL and VITE_SUPABASE_ANON_KEY. Never expose a service-role key or OpenAI key in VITE_ variables.

## Backend
Supabase project: lavetbgcwgswvlyyaqxx. Edge Functions: get-availability, create-booking, cancel-booking. Tenant data is separated by tenant_id and database policies.

## Vercel
Project name: stoclients. Framework: Vite; install command: pnpm install; build command: pnpm build; output directory: dist. Add VITE_SUPABASE_URL and VITE_SUPABASE_ANON_KEY as environment variables.

## Current milestone
The public studio page, service list, availability lookup, and booking submission are included. Owner dashboard, assistant, payments/refunds, reminders, studio settings/photo editor, and full browser/mobile E2E validation are not yet complete. Do not use demo fallback mode for real customer bookings.