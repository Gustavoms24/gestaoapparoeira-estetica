import type{Vehicle}from'./data';import{statusMessage,whatsappUrl}from'./messages';
export const labels=['Aguardando serviço','Em execução','Pronto para retirada','Entregue'];
export function Plate({plate}:{plate:string}){return <span className="plate"><span>BRASIL</span><b>{plate}</b></span>}
export function whatsapp(v:Vehicle,company?:string,pix?:string|null,notes?:{received_note?:string|null;ready_note?:string|null}){const url=whatsappUrl(v.phone,statusMessage(v,company,pix,notes));if(!url){alert('Cadastre um telefone brasileiro válido antes de abrir o WhatsApp.');return}window.open(url,'_blank','noopener,noreferrer')}
