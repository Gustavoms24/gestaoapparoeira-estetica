import {createClient,type Session} from '@supabase/supabase-js';
import type {Vehicle} from './data';
const env= (import.meta as ImportMeta & {env:Record<string,string|undefined>}).env;
const url=env.VITE_SUPABASE_URL;
const key=env.VITE_SUPABASE_PUBLISHABLE_KEY;
// A public browser key is intentional; never accept an administrative key.
const validUrl=typeof url==='string'&&/^https:\/\/[a-z0-9]+\.supabase\.co\/?$/.test(url);
export const cloud=validUrl&&key?.startsWith('sb_publishable_')?createClient(url!,key):null;
function safeError(error:{code?:string}){if(error.code==='23505')return Error('Já existe uma ordem ativa para esta placa.');if(error.code==='23514')return Error('Dados ou operação inválidos. Confira a ordem.');if(error.code==='42501'||error.code==='PGRST301')return Error('Acesso não autorizado. Entre novamente.');return Error('Não foi possível concluir a operação. Tente novamente.')}
export type Row={id:string;payload:Vehicle;revision:number};
export async function loadOrders():Promise<Row[]> {
 if(!cloud)throw Error('Conexão não configurada.');
 const rows:Row[]=[];for(let offset=0;;offset+=500){const {data,error}=await cloud.from('service_orders').select('id,payload,revision').order('id').range(offset,offset+499);if(error)throw safeError(error);const batch=data as Row[];rows.push(...batch);if(batch.length<500)return rows;}
}
export async function saveOrder(v:Vehicle,previous:Row|undefined):Promise<Row>{
 if(!cloud)throw Error('Conexão não configurada.');
 const query=previous?cloud.from('service_orders').update({payload:v}).eq('id',v.id).eq('revision',previous.revision):cloud.from('service_orders').insert({id:v.id,payload:v});
 const {data,error}=await query.select('id,payload,revision').maybeSingle();if(error)throw safeError(error);if(!data)throw Error('Este registro foi alterado em outro dispositivo. Atualize e tente novamente.');return data as Row;
}
export type {Session};
