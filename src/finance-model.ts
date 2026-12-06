// All monetary inputs are decimal strings of integer cents from PostgreSQL.
export type FinanceAmounts={service_billed:string;service_received:string;product_received:string;product_cost:string;expenses:string;cash_expenses:string;cash_advances:string;unknown_cost:number;legacy_undated:string};
export function financeTotals(data:FinanceAmounts){
 const cents=(value:string)=>{if(!/^\d+$/.test(value))throw Error('Valor financeiro inválido.');return BigInt(value)};
 const billed=cents(data.service_billed)+cents(data.product_received);
 const received=cents(data.service_received)+cents(data.product_received);
 const outflow=cents(data.cash_expenses)+cents(data.cash_advances);
 return {billed,received,outflow,net:received-outflow,result:billed-cents(data.product_cost)-cents(data.expenses),resultIncomplete:data.unknown_cost>0,legacyUndated:cents(data.legacy_undated)>BigInt(0)};
}
