import type{Vehicle}from'./data';
export function brazilPhone(phone:string|undefined|null){let n=(phone??'').replace(/\D/g,'');if(n.length===10||n.length===11)n='55'+n;return /^55\d{10,11}$/.test(n)?n:null}
export function statusMessage(v:Vehicle,company='Aroeira Estética Automotiva'){const status=['foi recebido e aguarda o início dos serviços.','está em atendimento.','está pronto para retirada.','foi entregue após a conclusão dos serviços.'][v.status]??'possui uma atualização no atendimento.';return 'Olá'+(v.client?.trim()?', '+v.client.trim():'')+'! Seu veículo '+v.model+', placa '+v.plate+', '+status+'\n\n'+company}
export function whatsappUrl(phone:string|undefined|null,message:string){const n=brazilPhone(phone);return n?'https://wa.me/'+n+'?text='+encodeURIComponent(message):null}
