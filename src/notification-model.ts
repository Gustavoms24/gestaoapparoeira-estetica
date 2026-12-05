import type{Vehicle}from'./data';
export type CommunicationKind='received'|'ready';
export type Communication={order_id:string;kind:CommunicationKind;confirmed:boolean;confirmed_at:string|null;revision:number;updated_at:string};
export type AlertKind='late'|'ready'|'payment'|'communication';
export type OperationalAlert={kind:AlertKind;order:Vehicle;noticeKind?:CommunicationKind};
export function communicationIndex(rows:Communication[]){return new Map(rows.map(r=>[r.order_id+':'+r.kind,r]))}
export function isConfirmed(index:Map<string,Communication>,id:string,kind:CommunicationKind){return index.get(id+':'+kind)?.confirmed===true}
export function operationalAlerts(orders:Vehicle[],rows:Communication[],now:number,communicationsKnown:boolean){
 const index=communicationIndex(rows),alerts:OperationalAlert[]=[];
 for(const order of orders){
  if(order.status<2&&typeof order.due==='number'&&now>order.due)alerts.push({kind:'late',order});
  if(order.status===2)alerts.push({kind:'ready',order});
  if(order.cents>(order.paid??0))alerts.push({kind:'payment',order});
  if(communicationsKnown&&order.status<3){const kind=order.status===2?'ready':'received';if(!isConfirmed(index,order.id,kind))alerts.push({kind:'communication',order,noticeKind:kind})}
 }
 const priority={late:0,ready:1,communication:2,payment:3};
 return alerts.sort((a,b)=>priority[a.kind]-priority[b.kind]||(a.kind==='late'?(a.order.due??0)-(b.order.due??0):a.kind==='ready'?(a.order.finish??a.order.entry)-(b.order.finish??b.order.entry):a.order.entry-b.order.entry)||a.order.id.localeCompare(b.order.id));
}
export function alertCounts(alerts:OperationalAlert[]){return {orders:new Set(alerts.map(a=>a.order.id)).size,late:alerts.filter(a=>a.kind==='late').length,ready:alerts.filter(a=>a.kind==='ready').length,payment:alerts.filter(a=>a.kind==='payment').length,communication:alerts.filter(a=>a.kind==='communication').length}}

// Never present a cached confirmation as verified while the server state is unknown.
export function communicationDisplayState(available:boolean,eligible:boolean,confirmed:boolean){return !eligible?'not-eligible':!available?'unknown':confirmed?'confirmed':'pending'}
export function notificationEmptyState(ordersKnown:boolean,communicationsKnown:boolean,filter:AlertKind|'all'){return !ordersKnown||(!communicationsKnown&&(filter==='all'||filter==='communication'))?'partial':'clear'}
