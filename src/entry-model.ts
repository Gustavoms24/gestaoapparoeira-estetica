import type{Customer,RegisteredVehicle}from'./registry-types';
export const plateKey=(s:string)=>s.replace(/[^a-z0-9]/gi,'').toUpperCase();
export const validPlate=(s:string)=>/^[A-Z]{3}-?[0-9][A-Z0-9][0-9]{2}$/.test(s.trim().toUpperCase());
export const sameName=(a:string,b:string)=>a.trim().toLowerCase()===b.trim().toLowerCase();
export function resetIdentityOnPlateChange(oldPlate:string,newPlate:string,linked:boolean){return plateKey(oldPlate)!==plateKey(newPlate)&&(linked||validPlate(oldPlate))}
export function vehicleIdentity(v:RegisteredVehicle,customers:Customer[]){const customer=customers.find(c=>c.id===v.customer_id)??null;return {model:v.model,color:v.color??'',client:customer?.name??'',phone:customer?.phone??'',customer}}
export function staleSelection<T extends {id:string;revision:number}>(selected:T|null,rows:T[]|undefined){return !!selected&&!!rows&&!rows.some(r=>r.id===selected.id&&r.revision===selected.revision)}
export function matchesSearch(s:string,q:string){return s.normalize('NFD').replace(/[\u0300-\u036f]/g,'').toLowerCase().includes(q.normalize('NFD').replace(/[\u0300-\u036f]/g,'').toLowerCase().trim())}

export function customerVehicles(c:Customer,vehicles:RegisteredVehicle[]){return vehicles.filter(v=>v.active&&v.customer_id===c.id)}
export function searchCustomers(customers:Customer[],vehicles:RegisteredVehicle[],query:string){
 const normalized=query.normalize('NFD').replace(/[\u0300-\u036f]/g,'').toLowerCase().trim().replace(/\s+/g,' ');
 const digits=query.replace(/\D/g,''),phoneQuery=!!digits&&/^[\d\s()+.\-]+$/.test(query.trim());
 const byCustomer=new Map<string,RegisteredVehicle[]>();
 for(const v of vehicles)if(v.active&&v.customer_id){const group=byCustomer.get(v.customer_id)??[];group.push(v);byCustomer.set(v.customer_id,group)}
 return customers.filter(c=>{
  if(!c.active)return false;
  if(!normalized)return true;
  const cars=byCustomer.get(c.id)??[];
  const fields=[c.name,c.phone??'',...cars.flatMap(v=>[v.model,v.plate,v.plate_key])].join(' ');
  return normalized.split(' ').every(word=>matchesSearch(fields,word))||(phoneQuery&&(c.phone??'').replace(/\D/g,'').includes(digits))||cars.some(v=>plateKey(query).length>=3&&v.plate_key.includes(plateKey(query)));
 }).sort((a,b)=>a.name.localeCompare(b.name,'pt-BR'));
}
