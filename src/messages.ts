import type{Vehicle}from'./data';
const defaultCompany='Aroeira Estética Automotiva';
const companyOf=(company?:string)=>company?.trim()||defaultCompany;
const greeting=(v:Vehicle)=>'Olá'+(v.client?.trim()?', '+v.client.trim():'')+'!';
const identification=(v:Vehicle)=>'Seu veículo '+v.model+', placa '+v.plate;
export function serviceLines(v:Vehicle){
 const items=v.items?.length?v.items.map(i=>i.name):[v.service];
 const names=items.map(n=>n.trim()).filter(Boolean);
 return names.length?names.map(n=>'• '+n).join('\n'):'• Conforme a ordem de serviço';
}
export function receivedMessage(v:Vehicle,company?:string){
 const name=companyOf(company);
 return [greeting(v),identification(v)+', foi recebido com sucesso na '+name+'.','Serviços programados:\n'+serviceLines(v),'Assim que os serviços forem concluídos, entraremos em contato para avisar que o veículo está pronto para retirada.','Qualquer dúvida, estamos à disposição.','Atenciosamente,\n'+name].join('\n\n')
}
export function readyMessage(v:Vehicle,company?:string){
 const name=companyOf(company);
 return [greeting(v),'Temos uma ótima notícia! '+identification(v)+', está pronto para retirada na '+name+'.','Serviços realizados:\n'+serviceLines(v),'Você já pode comparecer para retirar o veículo. Se desejar, nos informe o horário previsto para retirada.','Agradecemos a confiança! Qualquer dúvida, estamos à disposição.','Atenciosamente,\n'+name].join('\n\n')
}
export function messageActionLabel(status:number){return status===0?'Avisar recebimento':status===2?'Avisar retirada':status===1?'Avisar andamento':status===3?'Confirmar entrega':'Abrir WhatsApp'}
export function statusMessage(v:Vehicle,company?:string){
 const name=companyOf(company);
 if(v.status===0)return receivedMessage(v,name);
 if(v.status===2)return readyMessage(v,name);
 if(v.status===1)return [greeting(v),identification(v)+', está em atendimento na '+name+'.','Serviços programados:\n'+serviceLines(v),'Avisaremos você assim que o veículo estiver pronto para retirada.','Qualquer dúvida, estamos à disposição.','Atenciosamente,\n'+name].join('\n\n');
 if(v.status===3)return [greeting(v),identification(v)+', foi entregue após a conclusão dos serviços na '+name+'.','Serviços realizados:\n'+serviceLines(v),'Agradecemos a confiança e esperamos atendê-lo novamente!','Atenciosamente,\n'+name].join('\n\n');
 return [greeting(v),identification(v)+', possui uma atualização no atendimento.','Atenciosamente,\n'+name].join('\n\n')
}
export function brazilPhone(phone:string|undefined|null){let n=(phone??'').replace(/\D/g,'');if(n.length===10||n.length===11)n='55'+n;return /^55\d{10,11}$/.test(n)?n:null}
export function whatsappUrl(phone:string|undefined|null,message:string){const n=brazilPhone(phone);return n?'https://wa.me/'+n+'?text='+encodeURIComponent(message):null}
