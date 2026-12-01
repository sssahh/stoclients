alter table public.services
  add column if not exists description text not null default '';

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('studio-media', 'studio-media', true, 8388608, array['image/jpeg','image/png','image/webp','image/avif'])
on conflict (id) do update set public=true, file_size_limit=8388608, allowed_mime_types=excluded.allowed_mime_types;

drop policy if exists "Public can view studio media" on storage.objects;
create policy "Public can view studio media" on storage.objects
for select to public using (bucket_id='studio-media');

drop policy if exists "Studio members upload media to their tenant folder" on storage.objects;
create policy "Studio members upload media to their tenant folder" on storage.objects
for insert to authenticated with check (
  bucket_id='studio-media'
  and (storage.foldername(name))[1] ~ '^[0-9a-f-]{36}$'
  and public.is_tenant_member(((storage.foldername(name))[1])::uuid)
);

drop policy if exists "Studio members update media in their tenant folder" on storage.objects;
create policy "Studio members update media in their tenant folder" on storage.objects
for update to authenticated using (
  bucket_id='studio-media'
  and (storage.foldername(name))[1] ~ '^[0-9a-f-]{36}$'
  and public.is_tenant_member(((storage.foldername(name))[1])::uuid)
) with check (
  bucket_id='studio-media'
  and (storage.foldername(name))[1] ~ '^[0-9a-f-]{36}$'
  and public.is_tenant_member(((storage.foldername(name))[1])::uuid)
);

drop policy if exists "Studio members delete media in their tenant folder" on storage.objects;
create policy "Studio members delete media in their tenant folder" on storage.objects
for delete to authenticated using (
  bucket_id='studio-media'
  and (storage.foldername(name))[1] ~ '^[0-9a-f-]{36}$'
  and public.is_tenant_member(((storage.foldername(name))[1])::uuid)
);

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname='bookings_no_overlapping_bay_time'
      and conrelid='public.bookings'::regclass
  ) then
    alter table public.bookings
      add constraint bookings_no_overlapping_bay_time
      exclude using gist (
        bay_id with =,
        tstzrange(starts_at, occupied_until, '[)') with &&
      )
      where (status <> 'cancelled');
  end if;
end $$;

create or replace function public.is_tenant_member(tid uuid)
returns boolean
language sql
stable
security invoker
set search_path = public
as $$
  select exists (
    select 1 from public.tenant_members
    where tenant_id=tid and user_id=(select auth.uid())
  );
$$;

revoke all on function public.is_tenant_member(uuid) from public;
grant execute on function public.is_tenant_member(uuid) to anon, authenticated;
revoke all on function public.rls_auto_enable() from public, anon, authenticated;
