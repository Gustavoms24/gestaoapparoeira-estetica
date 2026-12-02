import assert from 'node:assert/strict';import {readFileSync} from 'node:fs';import ts from 'typescript';
async function moduleFrom(p){const source=readFileSync(new URL('../'+p,import.meta.url),'utf8');const output=ts.transpileModule(source,{compilerOptions:{target:ts.ScriptTarget.ES2022,module:ts.ModuleKind.ESNext}}).outputText;return import('data:text/javascript;base64,'+Buffer.from(output).toString('base64'))}
const {cashSummary,dayKey}=await moduleFrom('src/cash-model.ts');const {advance,duration,period}=await moduleFrom('src/data.ts');
const now=Date.parse('2026-12-01T12:00:00-03:00');const base={id:'a',model:'Teste',plate:'ABC-1D23',service:'Lavagem',cents:15000,status:0,entry:now-3600000};
assert.equal(dayKey(Date.parse('2026-12-01T02:59:59Z')),'2026-11-30');assert.equal(dayKey(Date.parse('2026-12-01T03:00:00Z')),'2026-12-01');
const a=advance(base,now-1800000),b=advance(a,now-600000),c=advance(b,now);assert.equal(c.status,3);assert.equal(c.delivery,now);assert.equal(duration(c,now+99999999),'1h 00min');assert.equal(period(a.start,b.finish),'0h 20min');assert.deepEqual(advance(c,now+1000),c);
const yesterday={...c,id:'b',cents:20000,delivery:Date.parse('2026-11-30T23:00:00-03:00')};const records=[base,a,b,c,c,yesterday,{...c,id:'invalid',delivery:undefined}];
let x=cashSummary(records,now,'Hoje','','');assert.equal(x.todayTotal,15000);assert.equal(x.monthTotal,15000);assert.equal(x.records.length,1);
x=cashSummary(records,now,'Semana','','');assert.equal(x.records.reduce((n,r)=>n+r.cents,0),35000);assert.equal(x.records.length,2);
x=cashSummary(records,now,'Personalizado','2026-11-30','2026-12-01');assert.equal(x.records.length,2);
assert.equal(cashSummary(records,now,'Personalizado','2026-02-30','2026-12-01').valid,false);assert.equal(cashSummary(records,now,'Personalizado','2026-12-02','2026-12-01').records.length,0);
console.log('Operational checks passed: lifecycle, frozen timers, Sao Paulo date boundaries, delivery totals, deduplication and invalid ranges.');

const {statusMessage,brazilPhone,whatsappUrl}=await moduleFrom('src/messages.ts');assert.equal(brazilPhone('(11) 99999-9999'),'5511999999999');assert.equal(brazilPhone('123'),null);assert.equal(whatsappUrl(undefined,'Teste'),null);assert.ok(statusMessage(c,'Empresa teste').includes('foi entregue'));assert.ok(statusMessage(b).includes('pronto para retirada'));assert.ok(whatsappUrl('11999999999','Olá & teste').includes(encodeURIComponent('Olá & teste')));console.log('WhatsApp draft checks passed.');
