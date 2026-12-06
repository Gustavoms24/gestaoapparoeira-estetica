import {createClient,type Session} from '@supabase/supabase-js';
import type {Vehicle} from './data';import{assertOnline}from'./connection-model';import type{SyncDomain}from'./sync-model';import{getAdminGrant}from'./admin-session';import{operationalOrderVisible}from'./admin-model';
const env= (import.meta as ImportMeta & {env:Record<string,string|undefined>}).env;
const url=env.VITE_SUPABASE_URL;
const key=env.VITE_SUPABASE_PUBLISHABLE_KEY;
// A public browser key is intentional; never accept an administrative key.
const validUrl=typeof url==='string'&&/^https:\/\/[a-z0-9]+\.supabase\.co\/?$/.test(url);
export const cloud=validUrl&&key?.startsWith('sb_publishable_')?createClient(url!,key):null;
function safeError(error:{code?:string;details?:string}){if(error.code==='P0001')return Error('Limite de operações atingido. Tente novamente em um minuto.');if(error.details==='catalog_price')return Error('O preço do catálogo mudou ou o valor histórico foi alterado. Atualize a seleção de serviços.');if(error.details==='vehicle_category')return Error('Confira a categoria do veículo e do cadastro.');if(error.details==='catalog_required')return Error('Selecione serviços cadastrados, sem duplicidade.');if(error.details==='legacy_prices')return Error('Os serviços e valores de uma ordem anterior devem ser preservados.');if(error.code==='40001')return Error('Este registro foi alterado em outro dispositivo. Atualize e tente novamente.');if(error.code==='23505')return Error(error.details==='duplicate_customer'?'Cliente já cadastrado com este nome e telefone. Atualize a busca e utilize o cadastro existente.':'Já existe uma ordem ativa ou um veículo cadastrado para esta placa.');if(error.code==='23514'&&error.details==='linked_identity')return Error('A placa ou o cliente está vinculado à ordem. A identificação não pode ser alterada diretamente.');if(error.code==='23514')return Error('Dados ou operação inválidos. Confira a ordem.');if(error.code==='42501'||error.code==='PGRST301')return Error('Acesso não autorizado. Entre novamente.');return Error('Não foi possível confirmar a operação. Atualize os dados antes de tentar novamente.')}
export class AccessDeniedError extends Error{}
export async function loadSyncVersion(domain:SyncDomain,signal?:AbortSignal):Promise<string>{if(!cloud)throw Error('Conexão não configurada.');const query=cloud.rpc('aroeira_sync_version',{p_domain:domain});const {data,error}=await (signal?query.abortSignal(signal):query);if(error){if(error.code==='42501'||error.code==='PGRST301')throw new AccessDeniedError('Esta conta não possui autorização para usar o aplicativo.');throw safeError(error)}if(typeof data!=='string'||!/^\d+$/.test(data))throw Error('Não foi possível confirmar a sincronização.');return data}
export function adminRpc(operation:string,args:Record<string,unknown>){const g=getAdminGrant();if(!cloud||!g)throw Error('Sessão administrativa bloqueada.');return cloud.rpc('aroeira_admin_request',{p_token:g.token,p_operation:operation,p_args:args})}
export function scopedRpc(operation:string,args:Record<string,unknown>){if(!cloud)throw Error('Conexão não configurada.');return getAdminGrant()?adminRpc(operation,args):cloud.rpc('aroeira_'+operation,args)}
export type Row={id:string;payload:Vehicle;revision:number;order_number?:string|null;order_numbers?:{number:string}|{number:string}[]|null;customer_id?:string|null;vehicle_id?:string|null;order_service_catalog_links?:{line_position:number;service_id:string}[]};
const unpack=(r:Row):Row=>({...r,payload:{...r.payload,orderRevision:r.revision,orderNumber:r.order_number??(Array.isArray(r.order_numbers)?r.order_numbers[0]?.number:r.order_numbers?.number)??undefined,customerId:r.customer_id??undefined,vehicleId:r.vehicle_id??undefined,catalogIds:(r.payload.items??[{name:r.payload.service,cents:r.payload.cents}]).map((_,i)=>r.order_service_catalog_links?.find(l=>l.line_position===i)?.service_id??null)}});
export async function loadOrders(signal?:AbortSignal):Promise<Row[]> {
 if(!cloud)throw Error('Conexão não configurada.');
 const accessQuery=cloud.rpc('aroeira_account_allowed');const access=await (signal?accessQuery.abortSignal(signal):accessQuery);if(access.error){if(access.error.code==='42501'||access.error.code==='PGRST301')throw new AccessDeniedError('Esta conta não possui autorização para usar o aplicativo.');throw safeError(access.error);}if(access.data!==true)throw new AccessDeniedError('Esta conta ainda não possui autorização para usar o aplicativo.');
 const rows:Row[]=[];let cursor:string|undefined;const admin=!!getAdminGrant();
 if(admin){for(;;){const q=adminRpc('orders',{after:cursor??null});const{data,error}=await(signal?q.abortSignal(signal):q);if(error)throw error.code==='42501'?new AccessDeniedError('Sessão administrativa bloqueada.'):safeError(error);const batch=data as Row[];rows.push(...batch.map(unpack));if(batch.length<500)return rows;cursor=batch[batch.length-1].id;}}
 for(;;){let q=cloud.from('service_orders').select('id,payload,revision,customer_id,vehicle_id,order_numbers(number),order_service_catalog_links(line_position,service_id)').order('id').limit(500);if(cursor!==undefined)q=q.gt('id',cursor);const {data,error}=await (signal?q.abortSignal(signal):q);if(error){if(error.code==='42501'||error.code==='PGRST301')throw new AccessDeniedError('Esta conta não possui autorização para usar o aplicativo.');throw safeError(error);}const batch=data as Row[];rows.push(...batch.map(unpack));if(batch.length<500)return rows.filter(r=>operationalOrderVisible(r.payload));cursor=batch[batch.length-1].id;}

}
export async function saveOrder(v:Vehicle,previous:Row|undefined):Promise<Row>{
 if(!cloud)throw Error('Conexão não configurada.');
 assertOnline();const editable=(order:Vehicle)=>({model:order.model,plate:order.plate,client:order.client,phone:order.phone,color:order.color,due:order.due,notes:order.notes,vehicleCategory:order.vehicleCategory,items:order.items??[{name:order.service,cents:order.cents}]});
 const old=previous?.payload;
 const oldPaid=old?.paid??0,newPaid=v.paid??0;
 let action:'create'|'edit'|'advance'|'receive',fields:Record<string,unknown>;
 if(!previous){action='create';fields=editable(v)}
 else if(old&&v.status===old.status+1&&newPaid===oldPaid){action='advance';fields={}}
 else if(old&&v.status===old.status&&newPaid>oldPaid){action='receive';fields={amount:newPaid-oldPaid,payment_method:v.paymentMethod??'unknown'}}
 else if(old&&v.status===old.status&&newPaid===oldPaid){action='edit';fields=editable(v)}
 else throw Error('Operação inválida.');
 const {data,error}=await scopedRpc('smart_order_command',{p_id:v.id,p_action:action,p_revision:previous?.revision??null,p_fields:fields,p_vehicle_id:action==='create'?v.vehicleId??null:null,p_vehicle_revision:action==='create'?v.registryRevision??null:null,p_customer_id:action==='create'?v.customerId??null:null,p_customer_revision:action==='create'?v.customerRevision??null:null,p_register:action==='create'&&!!v.registerOnSave,p_catalog_ids:action==='create'||action==='edit'?(v.items??[{name:v.service,cents:v.cents}]).map((_,i)=>v.catalogIds?.[i]??null):null});
 if(error)throw safeError(error);if(!data)throw Error('Não foi possível confirmar a operação.');return unpack(data as Row);
}
export type {Session};
