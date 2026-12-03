export type ConnectionState='offline'|'saving'|'syncing'|'partial'|'stale'|'online';
export function connectionState(s:{online:boolean;saving:boolean;syncing:boolean;failed:boolean;lastChecked:number|null;now:number}):ConnectionState{
 if(!s.online)return 'offline';if(s.saving)return 'saving';if(s.syncing)return 'syncing';if(s.failed)return 'partial';if(s.lastChecked===null||s.now-s.lastChecked>45000)return 'stale';return 'online';
}
export const connectionLabels:Record<ConnectionState,string>={offline:'Sem internet',saving:'Salvando alterações',syncing:'Sincronizando dados',partial:'Atualização incompleta',stale:'Atualização pendente',online:'Dados sincronizados'};
export function assertOnline(){if(typeof navigator!=='undefined'&&navigator.onLine===false)throw Error('Sem internet. Nenhuma operação foi enviada. Reconecte e tente novamente.')}
export function returnPage(target:string,current:string){return target===current?'Início':target}
