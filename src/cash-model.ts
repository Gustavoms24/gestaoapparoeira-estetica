import type {Vehicle} from './data';
export const zone='America/Sao_Paulo';
const dayFormatter=new Intl.DateTimeFormat('en-CA',{timeZone:zone,year:'numeric',month:'2-digit',day:'2-digit'});
export function dayKey(n:number){const p=dayFormatter.formatToParts(n);return ['year','month','day'].map(k=>p.find(x=>x.type===k)!.value).join('-')}
export const dateOf=(s:string)=>new Date(s+'T12:00:00Z');
export const shift=(s:string,n:number)=>{const d=dateOf(s);d.setUTCDate(d.getUTCDate()+n);return d.toISOString().slice(0,10)};
export const dayLabel=(s:string)=>new Intl.DateTimeFormat('pt-BR',{day:'2-digit',month:'short',timeZone:'UTC'}).format(dateOf(s));
export const sum=(v:Vehicle[])=>v.reduce((a,x)=>a+x.cents,0);
export type Range='Hoje'|'Semana'|'Mês'|'Personalizado';
export function cashSummary(vehicles:Vehicle[],now:number,range:Range,from:string,to:string){
 const today=dayKey(now),month=today.slice(0,7)+'-01',week=shift(today,-((dateOf(today).getUTCDay()+6)%7));
 const start=range==='Hoje'?today:range==='Semana'?week:range==='Mês'?month:from,end=range==='Personalizado'?to:today;
 const validDate=(d:string)=>/^\d{4}-\d{2}-\d{2}$/.test(d)&&Number.isFinite(dateOf(d).getTime())&&dateOf(d).toISOString().slice(0,10)===d;
 const valid=validDate(start)&&validDate(end)&&start<=end;
 const unique=Array.from(new Map(vehicles.filter(v=>v.status===3&&typeof v.delivery==='number'&&Number.isFinite(v.delivery)&&Math.abs(v.delivery)<=8640000000000000&&v.delivery<=now).map(v=>[v.id,v])).values());
 const inRange=(a:string,b:string)=>unique.filter(v=>{const d=dayKey(v.delivery!);return d>=a&&d<=b});
 return {today,month,start,end,valid,records:(valid?inRange(start,end):[]).sort((a,b)=>b.delivery!-a.delivery!),todayTotal:sum(inRange(today,today)),monthTotal:sum(inRange(month,today))};
}
