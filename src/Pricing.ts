export type PriceMode='fixed'|'from'|'agreement';
export const normalizePriceMode=(mode:unknown):PriceMode=>mode==='agreement'?'agreement':mode==='from'?'from':'fixed';
export function aggregatePriceMode(items:ReadonlyArray<{price_mode?:unknown}>):PriceMode{
 return items.some(s=>s.price_mode==='agreement')?'agreement':items.some(s=>s.price_mode==='from')?'from':'fixed';
}
export function formatServicePrice(mode:unknown,price:number):string{
 return mode==='agreement'?'По согласованию':(mode==='from'?'от ':'')+new Intl.NumberFormat('ru-RU',{style:'currency',currency:'RUB',maximumFractionDigits:2}).format(price||0);
}
