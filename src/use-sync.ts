import {useState,useEffect,useRef,useCallback}from'react';import{loadSyncVersion,AccessDeniedError}from'./cloud';import{readVersioned,type SyncDomain}from'./sync-model';import{withReadDeadline}from'./startup-model';
export function useSyncedData<T>(domain:SyncDomain,loader:(signal?:AbortSignal)=>Promise<T>,paused=false,interval=15000){
 const[data,setData]=useState<T|undefined>(undefined),[loading,setLoading]=useState(true),[error,setError]=useState(''),[refreshing,setRefreshing]=useState(false),[lastChecked,setLastChecked]=useState<number|null>(null);
 const current=useRef<{version:string;data:T}|null>(null),active=useRef(false),flight=useRef<Promise<boolean>|null>(null),epoch=useRef(0),loadRef=useRef(loader);loadRef.current=loader;
 const refresh=useCallback((force=false):Promise<boolean>=>{
  if(!active.current||(!force&&document.hidden))return Promise.resolve(false);
  if(flight.current){const pending=flight.current;return force?pending.then(()=>active.current?refresh(false):false):pending}
  if(navigator.onLine===false){setError('Sem internet. Os dados disponíveis podem estar desatualizados.');setLoading(false);return Promise.resolve(false)}
  const e=epoch.current;setRefreshing(true);
  const work=(async()=>{try{const result=await withReadDeadline(signal=>readVersioned(current.current,()=>loadSyncVersion(domain,signal),()=>loadRef.current(signal),force));if(!active.current||epoch.current!==e)return false;current.current=result;setData(result.data);setLastChecked(Date.now());setError('');return true}catch(err){if(active.current&&epoch.current===e){if(err instanceof AccessDeniedError){current.current=null;setData(undefined);setLastChecked(null)}setError(err instanceof Error?err.message:'Não foi possível atualizar os dados.')}return false}finally{if(active.current&&epoch.current===e)setLoading(false)}})();
  flight.current=work;void work.then(()=>{if(flight.current===work){flight.current=null;if(active.current)setRefreshing(false)}});return work;
 },[domain]);
 const replace=useCallback((value:T)=>{epoch.current++;current.current=null;setData(value);setLoading(false);setError('')},[]);
 const invalidate=useCallback(()=>{epoch.current++;current.current=null;setData(undefined);setLoading(true);setLastChecked(null)},[]);
 useEffect(()=>{active.current=true;return()=>{active.current=false;epoch.current++}},[]);
 useEffect(()=>{if(paused)return;void refresh();const sync=()=>{void refresh()};const t=window.setInterval(sync,interval);window.addEventListener('focus',sync);window.addEventListener('online',sync);document.addEventListener('visibilitychange',sync);return()=>{clearInterval(t);window.removeEventListener('focus',sync);window.removeEventListener('online',sync);document.removeEventListener('visibilitychange',sync)}},[paused,refresh,interval]);
 return {data,loading,error,refresh,replace,invalidate,refreshing,lastChecked};
}
