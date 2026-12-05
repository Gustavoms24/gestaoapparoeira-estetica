export type Product={id:string;name:string;description:string|null;category:string|null;barcode:string|null;sale_cents:number;cost_cents:number|null;stock:number;min_stock:number;active:boolean;revision:number;has_photo:boolean;created_at:string;updated_at:string};
export type ProductFields=Pick<Product,'name'|'description'|'category'|'barcode'|'sale_cents'|'cost_cents'|'min_stock'|'active'>;
export type MoveKind='entry'|'out'|'sale';
export type PaymentMethod='cash'|'pix'|'debit'|'credit'|'other';
export const paymentMethods=[{id:'cash',label:'Dinheiro'},{id:'pix',label:'Pix'},{id:'debit',label:'Débito'},{id:'credit',label:'Crédito'},{id:'other',label:'Outro'}] as const;
export type StockMovement={id:number;request_id:string;product_id:string;product_name:string;kind:MoveKind;quantity:number;stock_before:number;stock_after:number;unit_sale_cents:number|null;unit_cost_cents:number|null;total_sale_cents:number|null;total_cost_cents:number|null;payment_method:PaymentMethod|null;reason:string;product_revision:number;occurred_at:string};
export type MoveInput={product_id:string;request_id:string;revision:number;kind:MoveKind;quantity:number;payment_method:PaymentMethod|null;reason:string};
export type PhotoChange={mode:'keep'|'remove'|'replace';photo?:string};
export const moveLabels={entry:'Entrada',out:'Saída de estoque',sale:'Venda'};
export const lowStock=(p:Product)=>p.active&&p.stock<=p.min_stock;
export function units(raw:string,allowZero=false){if(!/^\d{1,7}$/.test(raw.trim()))throw Error('Informe uma quantidade inteira.');const n=Number(raw);if(n<(allowZero?0:1)||n>1000000)throw Error('Quantidade fora do limite.');return n}
export function resultingStock(stock:number,kind:MoveKind,qty:number){if(!Number.isSafeInteger(stock)||!Number.isSafeInteger(qty)||qty<=0||qty>1000000)return null;const n=stock+(kind==='entry'?qty:-qty);return n>=0&&n<=1000000?n:null}
export function inventorySummary(rows:Product[]){const active=rows.filter(p=>p.active);return {active:active.length,units:rows.reduce((a,p)=>a+p.stock,0),low:active.filter(lowStock).length,zero:active.filter(p=>p.stock===0).length,unpricedCost:rows.filter(p=>p.stock>0&&p.cost_cents===null).length}}
export function stockSaleTotals(rows:StockMovement[]){const sales=rows.filter(m=>m.kind==='sale');return {sales:sales.length,revenue:sales.reduce((a,m)=>a+(m.total_sale_cents??0),0),knownCost:sales.reduce((a,m)=>a+(m.total_cost_cents??0),0),unknownCost:sales.filter(m=>m.total_cost_cents===null).length}}
export const paymentLabel=(m:PaymentMethod|null)=>paymentMethods.find(x=>x.id===m)?.label??'—';
export const jpegDataUri=(photo:string)=>'data:image/jpeg;base64,'+photo;
