import type{Vehicle}from'./data';import type{Customer,RegisteredVehicle}from'./registry-types';
export type SearchKind='customer'|'vehicle'|'order';
export type SearchHit={kind:SearchKind;id:string;title:string;subtitle:string;extra:string;status?:number;cents?:number};
const norm=(s:string)=>s.normalize('NFD').replace(/[\u0300-\u036f]/g,'').toLowerCase().trim().replace(/\s+/g,' ');
const compact=(s:string)=>s.replace(/[^a-z0-9]/gi,'').toLowerCase();
export function historySummary(orders:Vehicle[],kind:'customer'|'vehicle',id:string|undefined){
 const history=id?orders.filter(o=>(kind==='customer'?o.customerId:o.vehicleId)===id).sort((a,b)=>b.entry-a.entry||a.id.localeCompare(b.id)):[];
 const delivered=history.filter(o=>o.status===3).sort((a,b)=>(b.delivery??b.entry)-(a.delivery??a.entry));
 return {history,last:history[0],lastDelivered:delivered[0],deliveredCount:delivered.length,deliveredCents:delivered.reduce((s,o)=>s+o.cents,0),activeCount:history.filter(o=>o.status<3).length};
}
export function buildSearchIndex(customers:Customer[],vehicles:RegisteredVehicle[],orders:Vehicle[]){
 const people=new Map(customers.filter(c=>c.active).map(c=>[c.id,c]));
 const cars=new Map<string,RegisteredVehicle[]>();
 for(const v of vehicles)if(v.active&&v.customer_id){const a=cars.get(v.customer_id)??[];a.push(v);cars.set(v.customer_id,a)}
 const linked=new Map<string,Vehicle[]>();for(const o of orders)if(o.customerId){const a=linked.get(o.customerId)??[];a.push(o);linked.set(o.customerId,a)}
 const entries:{hit:SearchHit;words:string;phones:string[];plates:string[];rank:number}[]=[];
 for(const c of people.values()){
  const vs=cars.get(c.id)??[],os=linked.get(c.id)??[];
  entries.push({hit:{kind:'customer',id:c.id,title:c.name,subtitle:c.phone??'Sem telefone',extra:vs.length?vs.slice(0,2).map(v=>v.model+' · '+v.plate).join(' / '):'Sem veículo vinculado'},words:norm([c.name,c.phone??'',...vs.flatMap(v=>[v.model,v.plate]),...os.flatMap(o=>[o.model,o.plate,o.service,...(o.items??[]).map(i=>i.name)])].join(' ')),phones:[c.phone??''],plates:[...vs.map(v=>v.plate),...os.map(o=>o.plate)],rank:0});
 }
 for(const v of vehicles)if(v.active){const c=people.get(v.customer_id??'');entries.push({hit:{kind:'vehicle',id:v.id,title:v.model,subtitle:v.plate,extra:c?.name??'Sem cliente vinculado'},words:norm([v.model,v.plate,v.brand??'',v.color??'',c?.name??'',c?.phone??''].join(' ')),phones:[c?.phone??''],plates:[v.plate],rank:0})}
 for(const o of orders){entries.push({hit:{kind:'order',id:o.id,title:o.model+' · '+o.plate,subtitle:[o.client??'Cliente não informado',o.orderNumber].filter(Boolean).join(' · '),extra:(o.items?.length?o.items.map(i=>i.name).join(' · '):o.service),status:o.status,cents:o.cents},words:norm([o.model,o.plate,o.client??'',o.phone??'',o.orderNumber??'',o.service,...(o.items??[]).map(i=>i.name)].join(' ')),phones:[o.phone??''],plates:[o.plate,o.orderNumber??''],rank:o.entry})}
 return entries;
}
export function searchIndex(index:ReturnType<typeof buildSearchIndex>,query:string){
 const q=norm(query);if(!q)return [];
 const digits=query.replace(/\D/g,''),phoneQuery=digits.length>=3&&/^[\d\s()+.\-]+$/.test(query.trim()),plateQuery=compact(query);
 return index.filter(e=>q.split(' ').every(w=>e.words.includes(w))||(phoneQuery&&e.phones.some(p=>p.replace(/\D/g,'').includes(digits)))||(plateQuery.length>=3&&e.plates.some(p=>compact(p).includes(plateQuery))))
 .sort((a,b)=>b.rank-a.rank||a.hit.title.localeCompare(b.hit.title,'pt-BR')).map(e=>e.hit)
}
export function operationMessage(kind:'create'|'edit'|'advance'|'receive',status?:number){if(kind==='create')return 'Entrada registrada · em serviço';if(kind==='edit')return 'Alterações salvas';if(kind==='receive')return 'Recebimento registrado';return status===0?'Serviço iniciado':status===1?'Serviço concluído':status===2?'Entrega registrada':'Ordem atualizada'}
