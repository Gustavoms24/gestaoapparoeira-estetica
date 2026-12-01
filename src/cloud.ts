import {createClient,type Session} from '@supabase/supabase-js';
import type {Vehicle} from './data';
const env= (import.meta as ImportMeta & {env:Record<string,string|undefined>}).env;
const url=env.VITE_SUPABASE_URL;
const key=env.VITE_SUPABASE_PUBLISHABLE_KEY;
export const cloud=url&&key?createClient(url,key):null;
export type Row={id:string;payload:Vehicle;revision:number};
export async function loadOrders():Promise<Row[]> {
 if(!cloud)throw Error('Conexão não configurada.');
 const rows:Row[]=[];for(let offset=0;;offset+=500){const {data,error}=await cloud.from('service_orders').select('id,payload,revision').order('id').range(offset,offset+499);if(error)throw error;const batch=data as Row[];rows.push(...batch);if(batch.length<500)return rows;}
}
export async function saveOrder(v:Vehicle,previous:Row|undefined):Promise<Row>{
 if(!cloud)throw Error('Conexão não configurada.');
 const query=previous?cloud.from('service_orders').update({payload:v}).eq('id',v.id).eq('revision',previous.revision):cloud.from('service_orders').insert({id:v.id,payload:v});
 const {data,error}=await query.select('id,payload,revision').maybeSingle();if(error)throw error;if(!data)throw Error('Este registro foi alterado em outro dispositivo. Atualize e tente novamente.');return data as Row;
}
export type {Session};
