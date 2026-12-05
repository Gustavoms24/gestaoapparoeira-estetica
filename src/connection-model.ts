export type ConnectionState='offline'|'saving'|'syncing'|'partial'|'stale'|'online';
export const FRESHNESS_MS=45000;
export function checkIsFresh(lastChecked:number|null,now:number){return lastChecked!==null&&Number.isFinite(lastChecked)&&Number.isFinite(now)&&now-lastChecked<=FRESHNESS_MS&&lastChecked-now<=FRESHNESS_MS}
export function connectionState(s:{online:boolean;saving:boolean;syncing:boolean;failed:boolean;lastChecked:number|null;now:number}):ConnectionState{
 if(!s.online)return 'offline';if(s.saving)return 'saving';if(s.syncing)return 'syncing';if(s.failed)return 'partial';if(!checkIsFresh(s.lastChecked,s.now))return 'stale';return 'online';
}
export const connectionLabels:Record<ConnectionState,string>={offline:'Sem internet',saving:'Salvando alterações',syncing:'Sincronizando dados',partial:'Atualização incompleta',stale:'Atualização pendente',online:'Dados sincronizados'};
export function assertOnline(){if(typeof navigator!=='undefined'&&navigator.onLine===false)throw Error('Sem internet. Nenhuma operação foi enviada. Reconecte e tente novamente.')}
export function returnPage(target:string,current:string){return target===current?'Início':target}

export function orderIdentityChanged(before:{id:string;plate:string;client?:string;phone?:string}[],after:{id:string;plate:string;client?:string;phone?:string}[]){const identity=(v:{plate:string;client?:string;phone?:string})=>{const digits=(v.phone??'').replace(/\D/g,'');return JSON.stringify([v.plate.replace(/[^a-z0-9]/gi,'').toUpperCase(),(v.client??'').trim().toLowerCase(),digits.length===10||digits.length===11?'55'+digits:digits])};const previous=new Map(before.map(v=>[v.id,identity(v)]));return after.some(v=>previous.has(v.id)&&previous.get(v.id)!==identity(v))||before.length>after.length||(()=>{const ids=new Set(after.map(v=>v.id));return before.some(v=>!ids.has(v.id))})()}
