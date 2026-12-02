import {useState,useEffect,useRef,useCallback}from'react';import{loadSyncVersion}from'./cloud';import{readVersioned,type SyncDomain}from'./sync-model';
export function useSyncedData<T>(domain:SyncDomain,loader:()=>Promise<T>,paused=false,interval=15000){
 const[data,setData]=useState<T|undefined>(undefined),[loading,setLoading]=useState(true),[error,setError]=useState('');
 const current=useRef<{version:string;data:T}|null>(null),active=useRef(false),flight=useRef<Promise<void>|null>(null),epoch=useRef(0),loadRef=useRef(loader);loadRef.current=loader;
 const refresh=useCallback((force=false):Promise<void>=>{
  if(!active.current||(!force&&document.hidden))return Promise.resolve();
  if(flight.current)return flight.current;
  const e=epoch.current;const work=(async()=>{try{const result=await readVersioned(current.current,()=>loadSyncVersion(domain),loadRef.current,force);if(active.current&&epoch.current===e){current.current=result;setData(result.data);setError('')}}catch(err){if(active.current&&epoch.current===e)setError(err instanceof Error?err.message:'Não foi possível atualizar os dados.')}finally{if(active.current&&epoch.current===e)setLoading(false)}})();
  flight.current=work;void work.finally(()=>{if(flight.current===work)flight.current=null});return work;
 },[domain]);
 const replace=useCallback((value:T)=>{epoch.current++;current.current=null;setData(value);setLoading(false);setError('')},[]);
 useEffect(()=>{active.current=true;return()=>{active.current=false;epoch.current++}},[]);
 useEffect(()=>{if(paused)return;void refresh(true);const sync=()=>{void refresh()};const t=window.setInterval(sync,interval);window.addEventListener('focus',sync);window.addEventListener('online',sync);document.addEventListener('visibilitychange',sync);return()=>{clearInterval(t);window.removeEventListener('focus',sync);window.removeEventListener('online',sync);document.removeEventListener('visibilitychange',sync)}},[paused,refresh,interval]);
 return {data,loading,error,refresh,replace};
}
