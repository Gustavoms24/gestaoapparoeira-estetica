import type{Customer,RegisteredVehicle}from'./registry-types';
export type EntrySeed={customerId?:string;vehicleId?:string};
export const nameKey=(s:string)=>s.normalize('NFD').replace(/[\u0300-\u036f]/g,'').toLowerCase().trim().replace(/\s+/g,' ');
export function phoneKey(s:string|null|undefined){const n=(s??'').replace(/\D/g,'');return n.length===10||n.length===11?'55'+n:n}
export function possibleDuplicates(customers:Customer[],name:string,phone:string,exclude?:string){
 const n=nameKey(name),p=phoneKey(phone),valid=/^55\d{10,11}$/.test(p);
 return customers.filter(c=>c.active&&c.id!==exclude).map(customer=>{const cn=nameKey(customer.name),sameName=n.length>=2&&cn===n,samePhone=valid&&phoneKey(customer.phone)===p;const similarName=n.length>=4&&(cn.includes(n)||n.includes(cn));return {customer,sameName,samePhone,similarName,exact:sameName&&samePhone}}).filter(x=>x.sameName||x.samePhone||x.similarName).sort((a,b)=>Number(b.exact)-Number(a.exact)||Number(b.samePhone)-Number(a.samePhone)||Number(b.sameName)-Number(a.sameName)||a.customer.name.localeCompare(b.customer.name,'pt-BR'));
}
export function resolveEntrySeed(seed:EntrySeed,customers:Customer[],vehicles:RegisteredVehicle[]){
 if(seed.vehicleId){const vehicle=vehicles.find(v=>v.active&&v.id===seed.vehicleId);if(!vehicle)return null;const customer=customers.find(c=>c.active&&c.id===vehicle.customer_id)??null;if(vehicle.customer_id&&!customer||seed.customerId&&customer?.id!==seed.customerId)return null;return {vehicle,customer}}
 const customer=customers.find(c=>c.active&&c.id===seed.customerId);return customer?{vehicle:null,customer}:null;
}
