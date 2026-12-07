import type{Vehicle}from'./data';
const defaultCompany='Aroeira Estética Automotiva';
const companyOf=(company?:string)=>company?.trim()||defaultCompany;
const greeting=(v:Vehicle)=>'Olá'+(v.client?.trim()?', '+v.client.trim():'')+'!';
const identification=(v:Vehicle)=>'Seu veículo '+v.model+', placa '+v.plate;
const currency=new Intl.NumberFormat('pt-BR',{style:'currency',currency:'BRL'});
const brl=(cents:number)=>currency.format(cents/100);
export const PIX_EXAMPLE='CHAVE PIX DE EXEMPLO — NÃO PAGAR';
export function usablePix(key?:string|null){const k=key?.trim();return k&&k.length<=140&&!/[\u0000-\u001f\u007f]/.test(k)&&k!==PIX_EXAMPLE?k:null}
export function paymentLines(v:Vehicle,pix?:string|null){const paid=Math.max(0,Math.min(v.cents,v.paid??0)),balance=Math.max(0,v.cents-paid),key=usablePix(pix);return ['Valor total: '+brl(v.cents),...(paid>0?['Valor recebido: '+brl(paid)]:[]),...(balance>0?['Saldo a pagar: '+brl(balance),key?'Chave Pix: '+key:'Para pagamento via Pix, solicite a chave à nossa equipe.']:['Pagamento integral registrado.'])].join('\n')}
export function serviceLines(v:Vehicle){
 const items=v.items?.length?v.items.map(i=>i.name):[v.service];
 const names=items.map(n=>n.trim()).filter(Boolean);
 return names.length?names.map(n=>'• '+n).join('\n'):'• Conforme a ordem de serviço';
}
export function receivedMessage(v:Vehicle,company?:string,note?:string|null){
 const name=companyOf(company);
 return [greeting(v),identification(v)+' foi recebido com sucesso na '+name+'.','Serviços programados:\n'+serviceLines(v),'Assim que os serviços forem concluídos, entraremos em contato para avisar que o veículo está pronto para retirada.','Qualquer dúvida, estamos à disposição.',...(note?.trim()?[note.trim()]:[]),'Atenciosamente,\n'+name].join('\n\n')
}
export function readyMessage(v:Vehicle,company?:string,pix?:string|null,note?:string|null){
 const name=companyOf(company);
 return [greeting(v),'Temos uma ótima notícia! '+identification(v)+' está pronto para retirada na '+name+'.','Serviços realizados:\n'+serviceLines(v),paymentLines(v,pix),'Você já pode comparecer para retirar o veículo. Se desejar, nos informe o horário previsto para retirada.','Agradecemos a confiança! Qualquer dúvida, estamos à disposição.',...(note?.trim()?[note.trim()]:[]),'Atenciosamente,\n'+name].join('\n\n')
}
export function messageActionLabel(status:number){return status===0||status===1?'Avisar recebimento':status===2?'Avisar retirada':status===3?'Confirmar entrega':'Abrir WhatsApp'}
export function statusMessage(v:Vehicle,company?:string,pix?:string|null,notes?:{received_note?:string|null;ready_note?:string|null}){
 const name=companyOf(company);
 if(v.status===0||v.status===1)return receivedMessage(v,name,notes?.received_note);
 if(v.status===2)return readyMessage(v,name,pix,notes?.ready_note);
 if(v.status===3)return [greeting(v),identification(v)+' foi entregue após a conclusão dos serviços na '+name+'.','Serviços realizados:\n'+serviceLines(v),'Agradecemos a confiança e esperamos atendê-lo novamente!','Atenciosamente,\n'+name].join('\n\n');
 return [greeting(v),identification(v)+' possui uma atualização no atendimento.','Atenciosamente,\n'+name].join('\n\n')
}
export function brazilPhone(phone:string|undefined|null){let n=(phone??'').replace(/\D/g,'');if(n.length===10||n.length===11)n='55'+n;return /^55\d{10,11}$/.test(n)?n:null}
export function whatsappUrl(phone:string|undefined|null,message:string){const n=brazilPhone(phone);return n?'https://wa.me/'+n+'?text='+encodeURIComponent(message):null}
