import {defineConfig,loadEnv} from 'vite';
export default defineConfig(({command,mode})=>{
 const env=loadEnv(mode,process.cwd(),'VITE_');
 const names=new Set(['VITE_SUPABASE_URL','VITE_SUPABASE_PUBLISHABLE_KEY']);
 if(Object.keys(env).some(k=>!names.has(k)&&!k.startsWith('VITE_VERCEL_')))throw new Error('Variável pública não autorizada na configuração do build.');
 if(command==='build'||env.VITE_SUPABASE_URL||env.VITE_SUPABASE_PUBLISHABLE_KEY){
  if(!/^https:\/\/dvyjuildvxanagizxmvo\.supabase\.co\/?$/.test(env.VITE_SUPABASE_URL??''))throw new Error('URL pública do Supabase inválida.');
  if(!/^sb_publishable_[A-Za-z0-9_-]+$/.test(env.VITE_SUPABASE_PUBLISHABLE_KEY??''))throw new Error('O build exige uma chave pública do Supabase; chaves administrativas são proibidas.');
 }
 // Vercel may inject VITE_VERCEL_* variables; exclude these from the browser bundle.
 return {envPrefix:[...names],build:{sourcemap:false,rollupOptions:{output:{manualChunks(id){if(id.includes('/node_modules/@supabase/'))return 'supabase';if(/\/node_modules\/(react|react-dom|scheduler)\//.test(id))return 'react-vendor';}}}}};
});
