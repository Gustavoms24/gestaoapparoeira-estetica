import type{Vehicle}from'./data';
export type NextNotice={orderId:string;kind:'received'|'ready'};
export function noticeAfterSave(before:Vehicle[],after:Vehicle[]):NextNotice|null{
 const previous=new Map(before.map(o=>[o.id,o]));
 for(const o of after){const old=previous.get(o.id);
  if(!old&&o.status===1)return {orderId:o.id,kind:'received'};
  if(old&&old.status===1&&o.status===2)return {orderId:o.id,kind:'ready'};
 }
 return null;
}
export function pendingNoticeOrder(notice:NextNotice|null,orders:Vehicle[]){if(!notice)return undefined;return orders.find(o=>o.id===notice.orderId&&(notice.kind==='received'?o.status<2:o.status===2))}
