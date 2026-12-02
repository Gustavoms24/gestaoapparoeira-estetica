export type StartupView='session-loading'|'session-error'|'configuration-error'|'login'|'orders-loading'|'orders-error'|'app';
export function startupView(s:{configured:boolean;ready:boolean;authenticated:boolean;hasRows:boolean;sessionError:string;orderError:string}):StartupView{
 if(!s.configured)return 'configuration-error';
 if(!s.ready)return s.sessionError?'session-error':'session-loading';
 if(!s.authenticated)return 'login';
 if(s.hasRows)return 'app';
 return s.orderError?'orders-error':'orders-loading';
}
// Timeout is a recovery boundary, not an artificial delay. Cancel read requests and ignore late results.
export async function withReadDeadline<T>(run:(signal:AbortSignal)=>Promise<T>,ms=18000):Promise<T>{
 const controller=new AbortController();let timer:ReturnType<typeof setTimeout>|undefined;
 try{return await Promise.race([Promise.resolve().then(()=>run(controller.signal)),new Promise<T>((_,reject)=>{timer=setTimeout(()=>{reject(Error('A conexão demorou mais que o esperado. Confira a internet e tente novamente.'));controller.abort()},ms)})])}
 finally{if(timer!==undefined)clearTimeout(timer)}
}
export async function retryRead<T>(read:()=>Promise<T>,signal:AbortSignal,canRetry:(error:unknown)=>boolean,delay=350):Promise<T>{
 try{return await read()}catch(error){if(signal.aborted||!canRetry(error))throw error}
 await new Promise<void>((resolve,reject)=>{if(signal.aborted){reject(Error('Consulta cancelada.'));return}const cancel=()=>{clearTimeout(timer);signal.removeEventListener('abort',cancel);reject(Error('Consulta cancelada.'))};const timer=setTimeout(()=>{signal.removeEventListener('abort',cancel);resolve()},delay);signal.addEventListener('abort',cancel,{once:true})});
 if(signal.aborted)throw Error('Consulta cancelada.');return read();
}
