import {useMemo,useState} from 'react';
import{Search,UserRound,CarFront,ChevronRight,CheckCircle2,RefreshCw,X,UserPlus}from'lucide-react';
import type{Customer,RegisteredVehicle}from'./registry-types';
import{searchCustomers,customerVehicles,plateKey}from'./entry-model';
type Props={customers:Customer[];vehicles:RegisteredVehicle[];selected:Customer|null;linked:RegisteredVehicle|null;plate:string;query:string;onQuery:(s:string)=>void;onSelect:(c:Customer)=>void;onVehicle:(v:RegisteredVehicle)=>void;onManual:()=>void;loading:boolean;error:string;onRefresh:()=>void};
export function CustomerPicker({customers,vehicles,selected,linked,plate,query,onQuery,onSelect,onVehicle,onManual,loading,error,onRefresh}:Props){
 const [expanded,setExpanded]=useState(false);
 const results=useMemo(()=>searchCustomers(customers,vehicles,query),[customers,vehicles,query]);
 const matches=results.slice(0,expanded?50:5);
 const selectedCars=selected?customerVehicles(selected,vehicles):[];
 const locked=!!linked?.customer_id;
 const current=linked?.id;
 return <div className="customer-picker">
 {error?<div className="customer-picker-notice" role="alert"><span>Não foi possível consultar os cadastros. Os dados manuais continuam disponíveis.</span><button type="button" className="outline-action" onClick={onRefresh}><RefreshCw size={15}/> Atualizar cadastros</button></div>:null}
 {selected?<div className="customer-selected"><div className="customer-selected-top"><span className="customer-avatar"><CheckCircle2 size={21}/></span><div><small>CLIENTE VINCULADO</small><strong>{selected.name}</strong><small>{selected.phone||'Sem telefone cadastrado'}</small></div>{!locked&&<button type="button" className="customer-change" onClick={()=>{onManual();onQuery('');setExpanded(false)}}>Trocar</button>}</div>
 {locked?<p className="customer-link-hint">Cliente identificado pelo veículo selecionado. Para trocar o cliente, altere primeiro a seleção do veículo.</p>:<p className="customer-link-hint">Nome e telefone preenchidos pelo cadastro. Selecione um veículo abaixo, ou mantenha a placa informada.</p>}
 {selectedCars.length>0&&<div className="customer-cars"><div className="customer-list-title">Veículos cadastrados <small>{selectedCars.length}</small></div>{selectedCars.map(v=><button type="button" key={v.id} className={'customer-car'+(current===v.id?' chosen':'')} disabled={!!error||current===v.id} onClick={()=>onVehicle(v)}><CarFront size={20}/><span><strong>{v.model}</strong><small>{v.plate}{v.plate_key===plateKey(plate)?' · Placa informada':''}</small></span>{current===v.id?<CheckCircle2 size={18}/>:<ChevronRight size={17}/>}</button>)}</div>}
 </div>:<>
 <div className="customer-picker-intro"><strong>Já é cliente?</strong><p>Pesquise e toque no cadastro para preencher os dados automaticamente.</p></div>
 <div className="customer-search"><Search size={19}/><input aria-label="Buscar cliente por nome, telefone ou placa" placeholder="Nome, telefone ou placa" autoComplete="off" value={query} onChange={e=>{onQuery(e.target.value);setExpanded(false)}}/>{query&&<button type="button" aria-label="Limpar busca" onClick={()=>{onQuery('');setExpanded(false)}}><X size={17}/></button>}</div>
 {loading&&!error?<p className="customer-picker-notice" role="status">Carregando clientes cadastrados…</p>:!error&&<><div className="customer-list-title" role="status">{query.trim()?(results.length===1?'1 cliente encontrado':results.length+' clientes encontrados'):'Clientes cadastrados'}<small>{!query.trim()?results.length:''}</small></div>
 {matches.length?<div className="customer-results">{matches.map(c=>{const cars=customerVehicles(c,vehicles);return <button key={c.id} type="button" className="customer-result" onClick={()=>{onSelect(c);onQuery('');setExpanded(false)}}><span className="customer-avatar"><UserRound size={20}/></span><span className="customer-result-copy"><strong>{c.name}</strong><small>{c.phone||'Sem telefone'}</small>{cars.length>0&&<small className="customer-vehicle-label"><CarFront size={13}/>{cars.slice(0,2).map(v=>v.model+' · '+v.plate).join(' / ')}{cars.length>2?' +'+(cars.length-2):''}</small>}</span><ChevronRight size={17}/></button>})}</div>:<div className="customer-picker-notice">{query.trim()?'Nenhum cliente encontrado. Confira a grafia ou tente o telefone ou placa.':'Nenhum cliente cadastrado ainda.'}</div>}
 {results.length>matches.length&&<button className="customer-more" type="button" onClick={()=>setExpanded(true)}>{expanded?'Refine a pesquisa para encontrar outros cadastros':'Mostrar mais clientes'}</button>}</>}
 <div className="customer-manual"><UserPlus size={18}/><span><strong>Cliente novo?</strong><small>Preencha nome e telefone nos campos abaixo.</small></span></div>
 </>}
 </div>
}
