\set ON_ERROR_STOP on
BEGIN;
DO $seed$
DECLARE
 v_id uuid;
 v_config jsonb := $json$
{
 "slug": "vag-service-demo",
 "name": "VAG Service",
 "demoMode": true,
 "demoSeed": "vag-service-preview-v1",
 "demoAsset": "vag-service",
 "tagline": "Диагностика, ремонт и обслуживание автомобилей",
 "description": "Специализированное обслуживание автомобилей Volkswagen, Audi, Škoda и SEAT. Диагностика, техническое обслуживание и ремонт — в одном техцентре.",
 "address": "Вологда, ул. Саммера, 70 к5",
 "phone": "+7 (8172) 70-27-32",
 "timezone": "Europe/Moscow",
 "socials": {"vk": "https://vk.ru/club90358918"},
 "mapUrl": "https://go.2gis.com/HpOhn",
 "demoServices": [
  {"name":"Компьютерная диагностика","description":"Проверка электронных систем автомобиля и выявление неисправностей.","icon":"diagnostic"},
  {"name":"Техническое обслуживание","description":"Регламентные работы и обслуживание автомобиля.","icon":"maintenance"},
  {"name":"Ремонт двигателя","description":"Диагностика и ремонт бензиновых двигателей.","icon":"engine"},
  {"name":"Ходовая часть","description":"Диагностика подвески и ремонт ходовой части.","icon":"chassis"},
  {"name":"Ремонт КПП","description":"Обслуживание и ремонт механических и автоматических коробок передач.","icon":"transmission"},
  {"name":"Климатические системы","description":"Диагностика, ремонт и обслуживание автомобильных климатических систем.","icon":"climate"}
 ],
 "hours": [
  {"weekday":0,"open":"","close":"","closed":true},
  {"weekday":1,"open":"09:00","close":"19:00","closed":false},
  {"weekday":2,"open":"09:00","close":"19:00","closed":false},
  {"weekday":3,"open":"09:00","close":"19:00","closed":false},
  {"weekday":4,"open":"09:00","close":"19:00","closed":false},
  {"weekday":5,"open":"09:00","close":"19:00","closed":false},
  {"weekday":6,"open":"09:00","close":"16:00","closed":false}
 ],
 "colors": {"background":"#111217","surface":"#1b1d24","accent":"#d94c43","text":"#f9f8f6"},
 "workPhotos": [], "infoCards": [], "services": [], "bays": []
}
$json$::jsonb;
BEGIN
 -- Do not overwrite or reactivate any existing studio. Default bookings stay blocked:
 -- no bookable services, no bays, no legal configurations, no account, no bookings.
 INSERT INTO public.tenants(slug,name,config,is_active)
 VALUES('vag-service-demo','VAG Service',v_config,true)
 ON CONFLICT(slug) DO NOTHING RETURNING id INTO v_id;
 IF v_id IS NULL THEN
  SELECT id INTO v_id FROM public.tenants WHERE slug='vag-service-demo'
    AND config->>'demoSeed'='vag-service-preview-v1' AND config->>'demoMode'='true';
  IF v_id IS NULL THEN RAISE EXCEPTION 'Slug vag-service-demo is already used by another studio. No changes were made.'; END IF;
  RAISE NOTICE 'The demo already exists; no changes were made.';
  RETURN;
 END IF;
 INSERT INTO public.tenant_hours(tenant_id,weekday,opens,closes,is_closed)
 SELECT v_id,(d->>'weekday')::integer,
 CASE WHEN (d->>'closed')::boolean THEN NULL ELSE (d->>'open')::time END,
 CASE WHEN (d->>'closed')::boolean THEN NULL ELSE (d->>'close')::time END,
 (d->>'closed')::boolean
 FROM jsonb_array_elements(v_config->'hours') d;
 IF (SELECT count(*) FROM public.tenant_hours WHERE tenant_id=v_id)<>7
 OR EXISTS(SELECT 1 FROM public.services WHERE tenant_id=v_id)
 OR EXISTS(SELECT 1 FROM public.bays WHERE tenant_id=v_id)
 OR EXISTS(SELECT 1 FROM public.bookings WHERE tenant_id=v_id)
 OR EXISTS(SELECT 1 FROM public.tenant_members WHERE tenant_id=v_id)
 OR EXISTS(SELECT 1 FROM public.legal_configurations WHERE tenant_id=v_id) THEN
  RAISE EXCEPTION 'Unexpected demo records; rolling back.';
 END IF;
 RAISE NOTICE 'VAG SERVICE DEMO CREATED: %',v_id;
END
$seed$;
COMMIT;
SELECT slug,name,is_active,config->>'demoMode' AS demo_mode
FROM public.tenants WHERE slug='vag-service-demo';
