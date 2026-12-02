import{CheckCircle2,X}from'lucide-react';
export type Notice={title:string;sequence:number};
export function OperationToast({notice,onClose}:{notice:Notice|null;onClose:()=>void}){return <div className="operation-toast-region" aria-live="polite" aria-atomic="true">{notice&&<div key={notice.sequence} className="operation-toast"><span className="operation-toast-icon"><CheckCircle2 size={23}/></span><span><strong>{notice.title}</strong><small>Operação confirmada</small></span><button type="button" aria-label="Dispensar confirmação" onClick={onClose}><X size={18}/></button></div>}</div>}
