# STOCLIENTS

Multi-tenant booking app for auto-service and detailing studios.

## Primary deployment

The canonical source is the `main` branch. The Russian-market installation runs on the existing self-hosted Yandex Cloud VM:

- Owner and customer pages: `https://153.51.190.14/s/<slug>/`
- Owner dashboard: `https://153.51.190.14/admin/<slug>`
- Superadmin dashboard: https://153.51.190.14/superadmin

`yandex-vm-test` remains the branch for validating future changes before promotion to main. Automatic Git deployments on Vercel are disabled in `vercel.json`. This does not remove previously published Vercel deployments or disconnect the Vercel account; the project owner must disable any obsolete public deployment separately.

### Existing VM

The existing working installation uses the directory names `~/stoclients-web-test`, `~/stoclients-supabase`, and `/var/www/stoclients-web-test`. These historical directory names do not restrict the service to test traffic. Do not initialize a new database or reinstall the base schema on a working server merely because main was promoted.

The VM uses the self-hosted database, Edge Functions, Nginx HTTPS proxy, and Vite frontend. Only publish changes after the corresponding schema and Edge Functions have been updated and their installation checks pass. The scripts under `deploy/yandex-vm/` target this existing layout; they are not generic production provisioning scripts.

## Studio workflow

1. Sign into the superadmin dashboard using an existing authorized administrator account.
2. Configure and publish the platform's verified legal documents.
3. Create a studio without setting its owner's credentials. Share the one-time registration link privately with the verified owner.
4. The owner registers their own email and password, configures services, working hours, media, and publishes the studio's verified legal documents.
5. The public booking form accepts multiple services in a single non-overlapping reservation. It blocks new bookings if the documents are missing or out of date.

The current system does not accept online payments or send promotional messages. Use account recovery links only for the verified recipient. Mail ownership is not independently verified without a configured confirmation flow.

## Legal readiness

See [legal deployment and launch checklist](deploy/yandex-vm/legal/README.md). Drafts, publication checks, consent versioning, and HTTPS are technical support for compliance, not a legal opinion or regulatory registration. Verify the actual operator details, contractual responsibilities, notifications, security measures, retention procedures, and Russian data and backup locations before accepting real customer data.

## Local development

```bash
corepack enable
pnpm install
cp .env.example .env.local
pnpm dev
```

Set `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY` for the browser app. Keep privileged keys outside the client build and never place them in Git. Use only a local or isolated synthetic test database for development. Do not commit real customers' data, credentials, consent records, backups, or private studio documents to this public repository.

## Security notes

Booking writes are made by Edge Functions. Database exclusion constraints prevent overlapping active reservations on the same bay. Multi-service reservations preserve the selected services and prices and use idempotency keys to prevent duplicate submissions. RLS protects tenant-scoped data, and legal settings must be published before new bookings can be created.
