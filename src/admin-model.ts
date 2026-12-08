export type AdminGrant={token:string;expires_at:string};
export const ADMIN_ONLY=['Administração','Implantação','Caixa','Histórico','Serviços','Dados da empresa','Relatórios','Central de relatórios','Produtos','Despesas','Funcionários','Convênios'] as const;
export const needsAdmin=(page:string)=>ADMIN_ONLY.some(p=>p===page)&&page!=='Administração';
export const validPin=(s:string)=>/^[0-9]{6}$/.test(s);
export function validGrant(g:unknown,now=Date.now()):g is AdminGrant{if(!g||typeof g!=='object')return false;const v=g as AdminGrant;return typeof v.token==='string'&&/^[a-f0-9]{64}$/.test(v.token)&&typeof v.expires_at==='string'&&Number.isFinite(Date.parse(v.expires_at))&&Date.parse(v.expires_at)>now;}
export const CHECKOUT_WINDOW=30*60*1000;
export function operationalOrderVisible(v:{status:number;delivery?:number},now=Date.now()){return v.status<3||(v.status===3&&typeof v.delivery==='number'&&v.delivery>=now-CHECKOUT_WINDOW)}
