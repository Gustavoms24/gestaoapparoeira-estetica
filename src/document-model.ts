import type{Vehicle,Service}from'./data';
export type DocumentSnapshot={number:string;company:string;entry:number;client:string;model:string;plate:string;color:string;items:Service[];cents:number;layout:1};
export type OrderDocument={order_id:string;version:number;issued_at:string;snapshot:DocumentSnapshot};
export function documentMatches(doc:OrderDocument,order:Vehicle,company?:string){
 const s=doc.snapshot,items=order.items?.length?order.items:[{name:order.service,cents:order.cents}];
 return doc.order_id===order.id&&s.number===order.orderNumber&&s.company===(company?.trim()||'Aroeira Estética Automotiva')&&s.entry===order.entry&&s.client===(order.client??'')&&s.model===order.model&&s.plate===order.plate&&s.color===(order.color??'')&&s.cents===order.cents&&s.items.length===items.length&&s.items.every((i,k)=>i.name===items[k].name&&i.cents===items[k].cents);
}
export function documentFileName(doc:OrderDocument){return doc.snapshot.number+'-v'+String(doc.version).padStart(2,'0')+'.pdf'}
export function validDocument(doc:OrderDocument){
 const s=doc?.snapshot;return !!s&&s.layout===1&&/^OS-\d{4}-\d{6,19}$/.test(s.number)&&Number.isSafeInteger(doc.version)&&doc.version>0&&Number.isFinite(Date.parse(doc.issued_at))&&Number.isSafeInteger(s.entry)&&Math.abs(s.entry)<=8640000000000000&&[s.company,s.client,s.model,s.plate,s.color].every(t=>typeof t==='string'&&t.length<=160)&&Array.isArray(s.items)&&s.items.length>=1&&s.items.length<=50&&s.items.every(i=>!!i&&typeof i.name==='string'&&i.name.length>=1&&i.name.length<=200&&Number.isSafeInteger(i.cents)&&i.cents>=0)&&Number.isSafeInteger(s.cents)&&s.cents>=0&&s.cents<=1000000000&&s.items.reduce((a,i)=>a+i.cents,0)===s.cents;
}
