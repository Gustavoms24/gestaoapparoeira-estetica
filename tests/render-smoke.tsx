import assert from 'node:assert/strict';
import React from 'react';import {renderToStaticMarkup} from 'react-dom/server';
import {ConnectionIndicator} from '../src/connection-indicator';import{CommunicationControl}from'../src/communication-control';import{Notifications}from'../src/notifications';import{Detail}from'../src/order-detail';import{Yard}from'../src/patio';import{EntryForm}from'../src/entry-form';import{Dashboard}from'../src/dashboard';import{Cash}from'../src/cash';import{Demo}from'../src/demo';import{GlobalSearch}from'../src/global-search';import{Registry}from'../src/registry';import{Catalog}from'../src/catalog';import{themes}from'../src/themes';import{operationalAlerts}from'../src/notification-model';
import type{Vehicle}from'../src/data';
const now=Date.parse('2026-12-03T15:00:00Z'),noop=()=>{},yes=async()=>true;
const base:Vehicle={id:'fixture',model:'EcoSport',plate:'TST-1A23',client:'Cliente teste',phone:'11999999999',service:'Lavagem',cents:15000,status:0,entry:now-3600000,items:[{name:'Lavagem',cents:15000}],due:now-1000};
const ready={...base,status:2,start:now-3000000,finish:now-1200000};const delivered={...ready,status:3,delivery:now,paid:15000};
const communication={rows:[],available:true,onRecord:yes};
const render=(node:React.ReactElement)=>renderToStaticMarkup(node);
for(const [state,label] of [['online','Dados sincronizados'],['offline','Sem internet'],['partial','Atualização incompleta'],['syncing','Sincronizando dados'],['saving','Salvando alterações'],['stale','Atualização pendente']] as const)assert.ok(render(<ConnectionIndicator state={state} lastChecked={now} disabled={false} onRefresh={noop}/>).includes(label));
for(const v of [base,{...base,status:1,start:now-1000},ready,delivered]){const html=render(<Detail vehicle={v} now={now} onBack={noop} onEdit={noop} onAdvance={noop} onPay={yes} communication={communication}/>);assert.ok(html.includes('Cliente e comunicação'));assert.ok(html.includes('Recebimentos da ordem'));assert.ok(html.includes('Lavagem'));if(v.status<2)assert.ok(html.includes('Disponível após concluir o serviço'))}
assert.ok(render(<Yard vehicles={[ready]} now={now} filter={-1} setFilter={noop} onNew={noop} onDetail={noop} onAdvance={noop} communication={communication}/>).includes('Avisar retirada'));
assert.ok(render(<Notifications alerts={operationalAlerts([base],[],now,true)} available={true} onRefresh={noop} onBack={noop} onOrder={noop}/>).includes('Prazo ultrapassado'));
assert.ok(render(<EntryForm vehicles={[]} onSave={yes} onClose={noop}/>).includes('Nova entrada'));
assert.ok(render(<EntryForm vehicle={base} vehicles={[base]} onSave={yes} onClose={noop}/>).includes('Editar ordem'));
assert.ok(render(<Dashboard vehicles={[base,ready]} now={now} onYard={noop} onCash={noop} onDetail={noop} onNew={noop}/>).includes('Operação'));
assert.ok(render(<Cash vehicles={[delivered]} now={now} onDetail={noop}/>).includes('Caixa'));
assert.ok(render(<Demo onExit={noop}/>).includes('Modo demonstração'));
assert.ok(render(<GlobalSearch orders={[base]} query="EcoSport" onQuery={noop} onBack={noop} onResult={noop}/>).includes('EcoSport'));
assert.ok(render(<Registry kind="customer" orders={[]} onBack={noop} onOrder={noop} onRelated={noop} onFeedback={noop}/>).includes('Clientes'));
assert.ok(render(<Catalog onBack={noop} onFeedback={noop}/>).includes('Serviços'));
assert.equal(themes.length,5);assert.equal(new Set(themes.map(t=>t.id)).size,5);
console.log('Static React rendering checks passed: six connection states, four order stages, yard, notifications, entry, dashboard, cash, demo, search, registry, catalog and five theme definitions.');

import{RegistryEditor,DuplicateNotice,MergeEditor}from'../src/registry-editor';import{possibleDuplicates}from'../src/customer-model';import type{Customer}from'../src/registry-types';const p:Customer={id:'p',name:'João Teste',phone:'11987650101',active:true,revision:1,created_at:new Date(now).toISOString(),updated_at:new Date(now).toISOString()};assert.ok(render(<RegistryEditor editor={{kind:'vehicle',customerId:p.id}} customers={[p]} vehicles={[]} saving={false} error="" onClose={noop} onUse={noop} onUseVehicle={noop} onSave={noop}/>).includes('João Teste'));assert.ok(render(<DuplicateNotice matches={possibleDuplicates([p],'JOAO TESTE','11987650101')} onUse={noop}/>).includes('Cliente já cadastrado'));assert.ok(render(<MergeEditor source={p} customers={[p]} vehicles={[]} ordersCount={0} saving={false} error="" onClose={noop} onMerge={noop}/>).includes('Unificar clientes'));console.log('Relationship screen rendering checks passed.');

import{OrderDocuments}from'../src/order-documents';assert.ok(render(<OrderDocuments order={{...base,orderNumber:'OS-2026-000001',orderRevision:1}}/>).includes('OS-2026-000001'));assert.ok(render(<OrderDocuments order={base}/>).includes('Aguardando sincronização'));console.log('Order document panel render checks passed.');

const partialHtml=render(<Notifications alerts={[]} available={false} ordersKnown={false} refreshDisabled={true} onRefresh={noop} onBack={noop} onOrder={noop}/>);assert.ok(partialHtml.includes('Consulta parcial'));assert.ok(!partialHtml.includes('Tudo em dia nesta categoria'));assert.ok(partialHtml.includes('disabled=""'));const offlineNotice=render(<CommunicationControl order={base} communication={{available:false,onRecord:yes,rows:[{order_id:base.id,kind:'received',confirmed:true,confirmed_at:new Date(now).toISOString(),revision:1,updated_at:new Date(now).toISOString()}]}}/>);assert.ok(offlineNotice.includes('Status indisponível'));assert.ok(!offlineNotice.includes('communication-symbol confirmed'));console.log('Offline and incomplete notification rendering checks passed.');
