import{cloud,AccessDeniedError,adminRpc,scopedRpc}from'./cloud';import{assertOnline}from'./connection-model';import{getAdminGrant}from'./admin-session';import type{Vehicle}from'./data';import type{Communication,CommunicationKind}from'./notification-model';
export async function loadCommunications(signal?:AbortSignal):Promise<Communication[]>{
 if(!cloud)throw Error('Conexão não configurada.');
 const rows:Communication[]=[];let offset=0;if(getAdminGrant()){let after_id:string|null=null,after_kind:string|null=null;for(;;){const q=adminRpc('communications',{after_id,after_kind});const{data,error}=await(signal?q.abortSignal(signal):q);if(error)throw error.code==='42501'?new AccessDeniedError('Sessão administrativa bloqueada.'):Error('Não foi possível consultar avisos.');const batch=data as Communication[];rows.push(...batch);if(batch.length<500)return rows;after_id=batch[batch.length-1].order_id;after_kind=batch[batch.length-1].kind}}
 for(;;){const q=cloud.from('order_communications').select('order_id,kind,confirmed,confirmed_at,revision,updated_at').order('order_id').order('kind').range(offset,offset+499);const {data,error}=await (signal?q.abortSignal(signal):q);if(error){if(error.code==='42501'||error.code==='PGRST301')throw new AccessDeniedError('Acesso não autorizado.');throw Error('Não foi possível consultar os avisos.')}const batch=data as Communication[];rows.push(...batch);if(batch.length<500)return rows;offset+=batch.length}
}
export async function saveCommunication(order:Vehicle,kind:CommunicationKind,confirmed:boolean,revision:number):Promise<Communication>{
 if(!cloud)throw Error('Conexão não configurada.');
 assertOnline();const {data,error}=await scopedRpc('communication_command',{p_order_id:order.id,p_kind:kind,p_confirmed:confirmed,p_revision:revision,p_phone:order.phone??null,p_client:order.client??null,p_plate:order.plate});
 if(error)throw Error(error.code==='40001'?'O aviso ou a identificação mudou em outro dispositivo. Atualize e confira novamente.':error.code==='23514'?'Confira o telefone e a etapa da ordem.':error.code==='42501'?'Ordem ou conta não autorizada.':error.code==='P0001'?'Limite de operações atingido. Aguarde um minuto.':'Não foi possível confirmar o registro do aviso.');
 if(!data)throw Error('Não foi possível confirmar o registro do aviso.');return data as Communication;
}
