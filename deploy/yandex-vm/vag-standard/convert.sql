\set ON_ERROR_STOP on
BEGIN;
DO $convert$
DECLARE
 t public.tenants%ROWTYPE;
 c jsonb;
 catalog jsonb;
BEGIN
 SELECT * INTO t FROM public.tenants WHERE slug='vag-service-demo' FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'VAG Service studio not found; no changes made.'; END IF;
 IF t.config->>'catalogImport'='vag-service-standard-v1' THEN
   RAISE NOTICE 'VAG Service is already converted; no changes made.'; RETURN;
 END IF;
 IF t.config->>'demoSeed' IS DISTINCT FROM 'vag-service-preview-v1' THEN
   RAISE EXCEPTION 'Unexpected studio configuration; no changes made.';
 END IF;
 IF jsonb_typeof(t.config->'demoServices') IS DISTINCT FROM 'array' THEN
   RAISE EXCEPTION 'Original service catalog not found; no changes made.';
 END IF;
 SELECT jsonb_agg(jsonb_build_object('slug',CASE d->>'icon'
  WHEN 'diagnostic' THEN 'computer-diagnostics'
  WHEN 'maintenance' THEN 'maintenance'
  WHEN 'engine' THEN 'engine-repair'
  WHEN 'chassis' THEN 'chassis-repair'
  WHEN 'transmission' THEN 'transmission-repair'
  WHEN 'climate' THEN 'climate-service'
  END,'name',d->>'name','description',d->>'description') ORDER BY ord)
 INTO catalog FROM jsonb_array_elements(t.config->'demoServices') WITH ORDINALITY AS j(d,ord);
 IF jsonb_array_length(coalesce(catalog,'[]'::jsonb))<>6
 OR EXISTS (SELECT 1 FROM jsonb_array_elements(catalog) s WHERE coalesce(s->>'slug','')='' OR coalesce(s->>'name','')='' OR s->>'description' IS NULL)
 OR (SELECT count(DISTINCT s->>'slug') FROM jsonb_array_elements(catalog) s)<>6
 THEN RAISE EXCEPTION 'Unexpected source service catalog; no changes made.'; END IF;
 c:=t.config-ARRAY['demoMode','demoSeed','demoAsset','demoServices']::text[];
 IF c ? 'catalogServices' THEN RAISE EXCEPTION 'Existing catalog needs manual review; no changes made.'; END IF;
 c:=c||jsonb_build_object('catalogImport','vag-service-standard-v1','catalogServices',catalog);
 IF coalesce(c->>'heroImage','')='' THEN c:=c||jsonb_build_object('heroImage','/demo/vag-service.webp'); END IF;
 IF coalesce(c->'infoCards','[]'::jsonb)='[]'::jsonb THEN
  c:=c||jsonb_build_object('infoCards',jsonb_build_array(
    jsonb_build_object('title','Специализация VAG','body','Volkswagen, Audi, Škoda и SEAT.'),
    jsonb_build_object('title','Диагностика и ремонт','body','Техническое обслуживание и ремонт автомобиля.'),
    jsonb_build_object('title','Стоимость по согласованию','body','Уточняйте стоимость и длительность работ у техцентра.')));
 END IF;
 -- Only this studio's public configuration changes. Existing account, services,
 -- appointments, hours and legal records are left unchanged.
 UPDATE public.tenants SET config=c WHERE id=t.id;
 RAISE NOTICE 'VAG Service: ordinary studio, six unpriced catalog entries imported.';
END $convert$;
COMMIT;
SELECT slug,name,config->>'catalogImport' AS template, jsonb_array_length(coalesce(config->'catalogServices','[]'::jsonb)) AS catalog_count FROM public.tenants WHERE slug='vag-service-demo';
