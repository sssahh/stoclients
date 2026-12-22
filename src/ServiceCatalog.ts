// A studio may publish a description before it has confirmed a price or duration.
// These entries are never a booking quote and never get sent to availability APIs.
export type CatalogService={slug:string;name:string;description:string};
export const catalogServices=(value:unknown):CatalogService[]=>{
 if(!Array.isArray(value))return [];
 const seen=new Set<string>();
 return value.filter((item):item is CatalogService=>{
  if(!item||typeof item.slug!=='string'||!/^[a-z0-9]+(?:-[a-z0-9]+)*$/.test(item.slug)||item.slug.length>40||typeof item.name!=='string'||!item.name.trim()||typeof item.description!=='string'||seen.has(item.slug))return false;
  seen.add(item.slug);return true;
 }).slice(0,100);
};
export function pendingCatalog(value:unknown,configured:ReadonlyArray<{slug:string;name:string}>){
 const slugs=new Set(configured.map(s=>s.slug)),names=new Set(configured.map(s=>s.name.trim().toLowerCase()));
 return catalogServices(value).filter(s=>!slugs.has(s.slug)&&!names.has(s.name.trim().toLowerCase()));
}
