import React,{useState,useEffect,useRef,useCallback}from'react';import{cloud,loadOrders,loadSyncVersion,saveOrder,AccessDeniedError,type Row,type Session}from'./cloud';import type{Vehicle}from'./data';import{readVersioned}from'./sync-model';import{startupView,withReadDeadline,retryRead}from'./startup-model';import{StartupScreen}from'./startup-screen';
export function CloudGate({children}:{children:(props:{initial:Vehicle[];persist:(next:Vehicle[],before:Vehicle[])=>Promise<Vehicle[]>;refresh:()=>Promise<Vehicle[]>;logout:()=>void})=>React.ReactNode}){
 const[session,setSession]=useState<Session|null>(null),[ready,setReady]=useState(false),[rows,setRows]=useState<Row[]|null>(null),[error,setError]=useState(''),[sessionError,setSessionError]=useState(''),[orderError,setOrderError]=useState(''),[busy,setBusy]=useState(false),[email,setEmail]=useState(''),[password,setPassword]=useState('');
 const cache=useRef<Row[]>([]);const owner=useRef<string|null>(null);const generation=useRef(0);const snapshot=useRef<{version:string;data:Row[]}|null>(null);const payloads=useRef<Vehicle[]>([]);const pending=useRef<{generation:number;promise:Promise<Vehicle[]>}|null>(null);const writeEpoch=useRef(0);
 useEffect(()=>{
  if(!cloud){setReady(true);return}
  let active=true,received=false;
  // INITIAL_SESSION is emitted by the auth client after restoring its stored session.
  // Keep one bootstrap path and do not call other Supabase methods inside the callback.
  const timer=setTimeout(()=>{if(active&&!received)setSessionError('Não foi possível confirmar a sessão. Confira a conexão e tente novamente.')},18000);
  const {data:{subscription}}=cloud.auth.onAuthStateChange((event,s)=>{
   if(!active||(event==='INITIAL_SESSION'&&received))return;
   received=true;clearTimeout(timer);setSessionError('');
   const id=s?.user.id??null;
   if(id!==owner.current){owner.current=id;generation.current++;cache.current=[];snapshot.current=null;payloads.current=[];writeEpoch.current++;setRows(null);setOrderError('')}
   setSession(s);setReady(true);
  });
  return()=>{active=false;clearTimeout(timer);subscription.unsubscribe()}
 },[]);
 const refresh=useCallback(()=>{const g=generation.current,epoch=writeEpoch.current;if(pending.current?.generation===g)return pending.current.promise;setOrderError('');const initial=snapshot.current===null;const promise=(async()=>{try{const result=await withReadDeadline(signal=>{const read=()=>readVersioned(snapshot.current,()=>loadSyncVersion('orders',signal),()=>loadOrders(signal));return initial?retryRead(read,signal,e=>!(e instanceof AccessDeniedError)):read()});if(g!==generation.current)throw Error('Sessão alterada.');if(epoch!==writeEpoch.current)return payloads.current;if(result!==snapshot.current){snapshot.current=result;cache.current=result.data;payloads.current=result.data.map(r=>r.payload);setRows(result.data)}setOrderError('');return payloads.current}catch(e){if(g===generation.current){if(e instanceof AccessDeniedError){cache.current=[];snapshot.current=null;payloads.current=[];setRows(null)}setOrderError(e instanceof Error?e.message:'Não foi possível carregar as ordens.')}throw e}})();pending.current={generation:g,promise};void promise.then(()=>{if(pending.current?.promise===promise)pending.current=null},()=>{if(pending.current?.promise===promise)pending.current=null});return promise},[]);
 useEffect(()=>{if(!session?.user.id)return;refresh().catch(()=>{})},[session?.user.id,refresh]);
 const persist=useCallback(async(next:Vehicle[],before:Vehicle[])=>{const g=generation.current;const byId=new Map(before.map(b=>[b.id,b]));const changed=next.filter(v=>{const old=byId.get(v.id);return old!==v&&JSON.stringify(v)!==JSON.stringify(old)});if(changed.length===0)return before;if(changed.length!==1)throw Error('Salve uma ordem por vez.');const v=changed[0];const prev=cache.current.find(r=>r.id===v.id);if(prev&&JSON.stringify(prev.payload)!==JSON.stringify(byId.get(v.id)))throw Error('Registro atualizado em outro dispositivo. Recarregue a tela.');writeEpoch.current++;const saved=await saveOrder(v,prev);if(g!==generation.current)throw Error('Sessão alterada.');cache.current=[...cache.current.filter(r=>r.id!==v.id),saved];snapshot.current=null;payloads.current=cache.current.map(r=>r.payload);setRows(cache.current);return payloads.current},[]);
 const view=startupView({configured:!!cloud,ready,authenticated:!!session,hasRows:rows!==null,sessionError,orderError});
 if(view==='configuration-error')return <StartupScreen error="Conexão com o banco não configurada."/>;
 if(view==='session-loading')return <StartupScreen message="Restaurando sessão"/>;
 if(view==='session-error')return <StartupScreen error={sessionError} onRetry={()=>window.location.reload()}/>;
 if(!session)return <div className="auth-screen"><img src={new URL('./logo-aroeira.webp',import.meta.url).href} alt="Aroeira"/><h1>AROEIRA</h1><form onSubmit={async e=>{e.preventDefault();if(busy)return;setBusy(true);setError('');try{const {error}=await cloud!.auth.signInWithPassword({email:email.trim(),password});if(error)setError('Não foi possível entrar. Confira e-mail e senha.');else setPassword('')}catch{setError('Falha de conexão. Tente novamente.')}finally{setBusy(false)}}}><label>E-mail<input type="email" required autoComplete="username" value={email} onChange={e=>setEmail(e.target.value)}/></label><label>Senha<input type="password" required autoComplete="current-password" value={password} onChange={e=>setPassword(e.target.value)}/></label>{error&&<p role="alert">{error}</p>}<button className="primary" disabled={busy}>{busy?'Entrando…':'Entrar'}</button></form></div>;
 if(view==='orders-loading')return <StartupScreen message="Carregando seus atendimentos"/>;
 if(view==='orders-error')return <StartupScreen error={orderError} onRetry={()=>{void refresh().catch(()=>{})}} onExit={()=>{void cloud!.auth.signOut()}}/>;
 return <React.Fragment key={session.user.id}>{children({initial:payloads.current,persist,refresh,logout:()=>{void cloud!.auth.signOut()}})}</React.Fragment>
}
