import type{CatalogService}from'./registry-types';
export type VehicleCategory='moto'|'small'|'medium';
export const categories=[{id:'moto',label:'Moto',hint:'Motocicletas'},{id:'small',label:'Carro pequeno',hint:'Veículos pequenos'},{id:'medium',label:'Carro médio',hint:'Inclui veículos grandes'}] as const;
export function categoryLabel(c?:VehicleCategory|null){return categories.find(x=>x.id===c)?.label??'Categoria não informada'}
export function categoryPrice(s:CatalogService,c:VehicleCategory|''){const n=c==='moto'?s.moto_cents:c==='small'?s.small_cents:c==='medium'?s.medium_cents:null;return typeof n==='number'&&Number.isSafeInteger(n)&&n>=0&&n<=1000000000?n:null}
export function priceInput(s:string):number|null{if(!s.trim())return null;if(!/^\d+(?:[.,]\d{1,2})?$/.test(s.trim()))throw Error('Informe um preço válido com até duas casas decimais.');const n=Math.round(Number(s.trim().replace(',','.'))*100);if(!Number.isSafeInteger(n)||n<0||n>1000000000)throw Error('Preço fora do limite.');return n}
export function priceFields(s:CatalogService){return categories.map(c=>({category:c.id,label:c.label,price:categoryPrice(s,c.id)}))}
export const meetingPresets=[{name:'Lavagem Premium',description:'Lavagem externa, aspiração completa, óleo protetivo da caixa de rodas e limpeza dos vidros.',moto_cents:null,small_cents:6400,medium_cents:7400},{name:'Lavagem Gold',description:'Lavagem externa, aspiração completa, limpeza dos vidros, tratamento dos plásticos, pretinho nos pneus e tratamento dos plásticos internos.',moto_cents:null,small_cents:8400,medium_cents:9400}] as const;
