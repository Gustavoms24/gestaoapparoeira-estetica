import type{Vehicle}from'./data';
const formatter=new Intl.DateTimeFormat('en-CA',{timeZone:'America/Sao_Paulo',year:'numeric',month:'2-digit',day:'2-digit'});
export function dateKey(n:number){const p=formatter.formatToParts(n);return ['year','month','day'].map(k=>p.find(x=>x.type===k)!.value).join('-')}
function shift(d:string,n:number){const date=new Date(d+'T12:00:00Z');date.setUTCDate(date.getUTCDate()+n);return date.toISOString().slice(0,10)}
const valid=(n:number|undefined):n is number=>typeof n==='number'&&Number.isFinite(n)&&Math.abs(n)<=8640000000000000;
const normalize=(s:string)=>s.trim().normalize('NFD').replace(/[\u0300-\u036f]/g,'').toLocaleLowerCase('pt-BR').replace(/\s+/g,' ');
export type DashboardPeriod='Hoje'|'Mês';
export function dashboardSummary(orders:Vehicle[],now:number,period:DashboardPeriod){
 const today=dateKey(now),start=period==='Hoje'?today:today.slice(0,7)+'-01',unique=[...new Map(orders.map(o=>[o.id,o])).values()];
 const active=unique.filter(o=>o.status>=0&&o.status<3),counts=[0,1,2].map(s=>active.filter(o=>o.status===s).length);
 const delivered=unique.filter(o=>o.status===3&&valid(o.delivery)&&o.delivery<=now);
 const inPeriod=delivered.filter(o=>dateKey(o.delivery!)>=start&&dateKey(o.delivery!)<=today);
 const entries=unique.filter(o=>valid(o.entry)&&o.entry<=now&&dateKey(o.entry)>=start&&dateKey(o.entry)<=today).length;
 const clients=new Set(inPeriod.map(o=>o.customerId).filter(Boolean)).size,unlinked=inPeriod.filter(o=>!o.customerId).length;
 const ranking=new Map<string,{name:string;count:number;cents:number}>();
 for(const o of [...inPeriod].sort((a,b)=>b.delivery!-a.delivery!)){
  const lines=o.items?.length?o.items:[{name:o.service,cents:o.cents}];
  lines.forEach((line,i)=>{const key=o.catalogIds?.[i]?'id:'+o.catalogIds[i]:'name:'+normalize(line.name);const prev=ranking.get(key);if(prev){prev.count++;prev.cents+=line.cents}else ranking.set(key,{name:line.name,count:1,cents:line.cents})});
 }
 const days=Array.from({length:7},(_,i)=>{const key=shift(today,i-6),rows=delivered.filter(o=>dateKey(o.delivery!)===key);return {key,count:rows.length,cents:rows.reduce((a,o)=>a+o.cents,0)}});
 const total=inPeriod.reduce((a,o)=>a+o.cents,0);
 return {today,active,counts,activeTotal:active.reduce((a,o)=>a+o.cents,0),entries,delivered:inPeriod.length,total,ticket:inPeriod.length?Math.round(total/inPeriod.length):0,clients,unlinked,ranking:[...ranking.values()].sort((a,b)=>b.count-a.count||b.cents-a.cents||a.name.localeCompare(b.name,'pt-BR')).slice(0,5),days};
}
