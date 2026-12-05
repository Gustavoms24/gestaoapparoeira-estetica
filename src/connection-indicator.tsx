import{CheckCircle2,WifiOff,RefreshCw,AlertCircle,Clock}from'lucide-react';import{connectionLabels,type ConnectionState}from'./connection-model';
const formatter=new Intl.DateTimeFormat('pt-BR',{hour:'2-digit',minute:'2-digit',second:'2-digit',timeZone:'America/Sao_Paulo'});
export function ConnectionIndicator({state,lastChecked,onRefresh,disabled}:{state:ConnectionState;lastChecked:number|null;onRefresh:()=>void;disabled:boolean}){
 const I=state==='online'?CheckCircle2:state==='offline'?WifiOff:state==='partial'?AlertCircle:state==='stale'?Clock:RefreshCw;
 return <div className={'connection-strip '+state}><div className="connection-copy"><I size={15} className={state==='saving'||state==='syncing'?'connection-spin':''}/><span role="status">{connectionLabels[state]}</span></div><div className="connection-meta">{lastChecked!==null&&<small title="Última consulta concluída de ordens, avisos e empresa (horário de São Paulo)">{formatter.format(lastChecked)}</small>}<button type="button" aria-label="Atualizar dados do aplicativo" title="Atualizar ordens, avisos e empresa" disabled={disabled} onClick={onRefresh}><RefreshCw size={15}/></button></div></div>
}
