-- Run after creating and confirming the owner's account in Supabase Auth.
-- Replace owner@example.com with the exact email used for that account.
insert into public.tenant_members (tenant_id, user_id, role)
select t.id, u.id, 'owner'
from public.tenants t
join auth.users u on lower(u.email) = lower('boribulka@yandex.ru')
where t.slug = 'demo'
on conflict (tenant_id, user_id) do nothing;

-- Verify exactly which studio membership was added.
select t.slug, t.name, m.role, u.email
from public.tenant_members m
join public.tenants t on t.id = m.tenant_id
join auth.users u on u.id = m.user_id
where t.slug = 'demo'
  and lower(u.email) = lower('boribulka@yandex.ru');
