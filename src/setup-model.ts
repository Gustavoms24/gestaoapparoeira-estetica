export type SetupInput={pin:boolean;company:boolean;pix:boolean;services:{active:boolean;moto_cents?:number|null;small_cents?:number|null;medium_cents?:number|null}[];expenseCategories:number;employees:number};
const priced=(n:unknown)=>typeof n==='number'&&Number.isSafeInteger(n)&&n>=0&&n<=1000000000;
export function setupSummary(input:SetupInput){
 const active=input.services.filter(s=>s.active);
 const small=active.filter(s=>priced(s.small_cents)).length,medium=active.filter(s=>priced(s.medium_cents)).length,moto=active.filter(s=>priced(s.moto_cents)).length;
 const rows=[
 {name:'PIN administrativo',page:'Administração',done:input.pin,required:true,detail:input.pin?'PIN configurado':'Defina o PIN do responsável.'},
 {name:'Dados comerciais',page:'Dados da empresa',done:input.company,required:true,detail:input.company?'Cadastro salvo':'Informe e salve os dados da empresa.'},
 {name:'Catálogo de serviços',page:'Serviços',done:small>0&&medium>0,required:true,detail:small+' pequeno(s) · '+medium+' médio(s) · '+moto+' moto(s) com preço. Revise todos os serviços antes de atender.'},
 {name:'Chave Pix',page:'Dados da empresa',done:input.pix,required:false,detail:input.pix?'Chave cadastrada; confira a titularidade.':'Opcional; necessária para incluir a chave nos avisos.'},
 {name:'Categorias de despesas',page:'Despesas',done:input.expenseCategories>0,required:false,detail:input.expenseCategories+' categoria(s) ativa(s). Cadastre antes de registrar despesas.'},
 {name:'Cadastro da equipe',page:'Funcionários',done:input.employees>0,required:false,detail:input.employees+' funcionário(s) ativo(s). Vincule e teste cada conta antes de liberar acesso.'}
 ];return {rows,requiredDone:rows.filter(r=>r.required&&r.done).length,requiredTotal:rows.filter(r=>r.required).length};
}
export function adminIdentityChanged(previous:string|null|undefined,next:string|null){return previous!==undefined&&previous!==null&&previous!==next}
