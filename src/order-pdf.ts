// PDF 1.4, A4, text-only WinAnsi core fonts and an embedded RGB JPEG logo.
// Every stream is ASCII (including hex-encoded text and JPEG), so xref offsets are byte-exact.
import type{OrderDocument}from'./document-model';
const accents='€‚ƒ„…†‡ˆ‰Š‹ŒŽ‘’“”•–—˜™š›œžŸ';
const codes=[128,130,131,132,133,134,135,136,137,138,139,140,142,145,146,147,148,149,150,151,152,153,154,155,156,158,159];
const special=new Map(Array.from(accents,(c,i)=>[c,codes[i]]));
const byte=(c:string)=>{const n=c.charCodeAt(0);return n>=32&&n<=126||n>=160&&n<=255?n:special.get(c)??63};
const clean=(t:string)=>t.normalize('NFC').replace(/[\r\n\t\u00a0]+/g,' ').replace(/\s+/g,' ').trim();
const hex=(t:string)=>Array.from(clean(t),c=>byte(c).toString(16).padStart(2,'0')).join('');
export function hasUnsupportedDocumentText(doc:OrderDocument){const s=doc.snapshot;return [s.company,s.client,s.model,s.plate,s.color,...s.items.map(i=>i.name)].some(t=>Array.from(clean(t)).some(c=>c!=='?'&&byte(c)===63))}
const fmt=(n:number)=>'R$ '+(n/100).toLocaleString('pt-BR',{minimumFractionDigits:2,maximumFractionDigits:2});
const date=(n:number)=>new Intl.DateTimeFormat('pt-BR',{dateStyle:'short',timeZone:'America/Sao_Paulo'}).format(n);
const W=595.28,H=841.89,M=44,R=W-M;
const ink='0.10 0.10 0.12',muted='0.35 0.35 0.39',red='0.72 0.08 0.17',line='0.87 0.87 0.89',light='0.96 0.96 0.97';
export function documentTextWidth(t:string,size:number,bold=false){return Array.from(clean(t)).reduce((sum,c)=>{const base=c.normalize('NFD')[0];const w=/[ilI.,:;!|'\x60]/.test(base)?.34:/[MW@%&]/.test(base)?1:/[A-Z]/.test(base)?.78:/[0-9]/.test(base)?.58:/[\s]/.test(base)?.30:/[a-z]/.test(base)?.65:.80;return sum+w*size},0)*(bold?1.03:1)}
export function wrapDocumentText(t:string,maxWidth:number,size:number,bold=false){const rows:string[]=[];let row='';for(const word of clean(t).split(' ')){if(!word)continue;if(row&&documentTextWidth(row+word,size,bold)>maxWidth){rows.push(row);row=''}for(const c of Array.from(word)){if(row&&documentTextWidth(row+c,size,bold)>maxWidth){rows.push(row);row=''}row+=c}row+=' ';}if(row.trim())rows.push(row.trim());return rows.map(r=>r.trim()).filter(Boolean).length?rows.map(r=>r.trim()).filter(Boolean):['-']}
const amountWidth=(s:string,size:number)=>Array.from(s).reduce((a,c)=>a+(/[0-9$]/.test(c)?.556:c==='R'?.722:/[., ]/.test(c)?.278:.65),0)*size;
export function createOrderPdf(doc:OrderDocument,logo?:Uint8Array):Uint8Array{
 const s=doc.snapshot,objects:string[]=['','', '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>','<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>'];
 const add=(t:string)=>{objects.push(t);return objects.length};
 let logoId=0;if(logo?.length){const image=Array.from(logo,b=>b.toString(16).padStart(2,'0')).join('')+'>';logoId=add('<< /Type /XObject /Subtype /Image /Width 240 /Height 240 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter [/ASCIIHexDecode /DCTDecode] /Length '+image.length+' >>\nstream\n'+image+'\nendstream')}
 const pages:string[][]=[];let ops:string[]=[],y=0;
 const txt=(x:number,y:number,t:string,size=11,bold=false,color=ink)=>ops.push('BT /F'+(bold?2:1)+' '+size+' Tf '+color+' rg 1 0 0 1 '+x.toFixed(2)+' '+(H-y).toFixed(2)+' Tm <'+hex(t)+'> Tj ET');
 const rect=(x:number,y:number,w:number,h:number,c:string)=>ops.push(c+' rg '+x+' '+(H-y-h).toFixed(2)+' '+w+' '+h+' re f');
 const rule=(y:number)=>ops.push(line+' RG 0.65 w '+M+' '+(H-y).toFixed(2)+' m '+R+' '+(H-y).toFixed(2)+' l S');
 const amount=(t:string,y:number,size=11,bold=false)=>txt(R-12-amountWidth(t,size),y,t,size,bold);
 const startPage=(first:boolean)=>{ops=[];pages.push(ops);rect(M,40,R-M,3,red);if(logoId){ops.push('q 58 0 0 58 '+M+' '+(H-48-58).toFixed(2)+' cm /Logo Do Q')}const x=logoId?M+70:M;let a=64;for(const t of wrapDocumentText(s.company,R-x-4,14,true)){txt(x,a,t,14,true);a+=18}y=Math.max(a+8,logoId?140:118);txt(M,y,'ORDEM DE SERVIÇO',20,true);y+=22;txt(M,y,s.number+'  |  Versão '+doc.version,11,true,red);y+=17;txt(M,y,'Entrada: '+date(s.entry)+'  |  Emissão: '+date(Date.parse(doc.issued_at)),10,false,muted);y+=18;rule(y);y+=23;if(first){txt(M,y,'CLIENTE',9,true,red);y+=17;for(const t of wrapDocumentText(s.client,R-M-4,12,true)){txt(M,y,t,12,true);y+=15}y+=10;txt(M,y,'VEÍCULO',9,true,red);y+=17;for(const t of wrapDocumentText(s.model,R-M-4,12,true)){txt(M,y,t,12,true);y+=15}for(const t of wrapDocumentText('Placa: '+s.plate+(s.color?'  |  Cor: '+s.color:''),R-M-4,11)){txt(M,y,t,11);y+=15}
 y+=8}else{txt(M,y,'SERVIÇOS CONTRATADOS - continuação',11,true);y+=20}};
 const tableHead=()=>{rect(M,y,R-M,26,light);txt(M+10,y+17,'SERVIÇOS CONTRATADOS',9,true,muted);txt(R-70,y+17,'VALOR',9,true,muted);y+=26};
 startPage(true);tableHead();
 for(const [index,item] of s.items.entries()){const rows=wrapDocumentText(item.name,R-M-150,11),height=Math.max(32,rows.length*15+15);const reserve=index===s.items.length-1?62:0;if(y+height+reserve>H-105){startPage(false);tableHead()}rows.forEach((t,k)=>txt(M+10,y+18+k*15,t,11));amount(fmt(item.cents),y+18);y+=height;rule(y)}
 if(y+62>H-105){startPage(false)}
 y+=14;rect(M,y,R-M,47,light);txt(M+12,y+29,'VALOR TOTAL',11,true);amount(fmt(s.cents),y+29,17,true);
 const pageIds:number[]=[];pages.forEach((p,i)=>{ops=p;rule(H-61);txt(M,H-45,'Documento de serviço não fiscal',9,false,muted);txt(R-66,H-45,(i+1)+' / '+pages.length,9,false,muted);const stream=p.join('\n')+'\n';const content=add('<< /Length '+stream.length+' >>\nstream\n'+stream+'endstream');pageIds.push(add('<< /Type /Page /Parent 2 0 R /MediaBox [0 0 '+W+' '+H+'] /Resources << /Font << /F1 3 0 R /F2 4 0 R >>'+(logoId?' /XObject << /Logo '+logoId+' 0 R >>':'')+' >> /Contents '+content+' 0 R >>'))});
 objects[0]='<< /Type /Catalog /Pages 2 0 R >>';objects[1]='<< /Type /Pages /Count '+pageIds.length+' /Kids ['+pageIds.map(id=>id+' 0 R').join(' ')+'] >>';
 let out='%PDF-1.4\n% Aroeira OS layout 1\n',offsets=[0];objects.forEach((obj,i)=>{offsets.push(out.length);out+=(i+1)+' 0 obj\n'+obj+'\nendobj\n'});const xref=out.length;out+='xref\n0 '+offsets.length+'\n0000000000 65535 f \n'+offsets.slice(1).map(n=>String(n).padStart(10,'0')+' 00000 n \n').join('')+'trailer\n<< /Size '+offsets.length+' /Root 1 0 R >>\nstartxref\n'+xref+'\n%%EOF\n';
 return new TextEncoder().encode(out);
}
