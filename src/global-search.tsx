import{useMemo,useState}from'react';
import{ArrowLeft,Search,Users,CarFront,ClipboardList,ChevronRight,X,RefreshCw}from'lucide-react';
import type{Vehicle}from'./data';import{money,states}from'./data';
import{loadRegistry}from'./registry-api';import{useSyncedData}from'./use-sync';
import{buildSearchIndex,searchIndex,type SearchHit,type SearchKind}from'./experience-model';
const groups=[{kind:'customer',label:'Clientes',I:Users},{kind:'vehicle',label:'Veículos',I:CarFront},{kind:'order',label:'Ordens',I:ClipboardList}] as const;
export function GlobalSearch({orders,query,onQuery,onBack,onResult}:{orders:Vehicle[];query:string;onQuery:(q:string)=>void;onBack:()=>void;onResult:(h:SearchHit)=>void}){
 const sync=useSyncedData('registry',loadRegistry);const [filter,setFilter]=useState<'all'|SearchKind>('all'),[limit,setLimit]=useState(8);
 const index=useMemo(()=>buildSearchIndex(sync.data?.customers??[],sync.data?.vehicles??[],orders),[sync.data,orders]);
 const results=useMemo(()=>searchIndex(index,query),[index,query]);
 return <section className="global-search"><div className="registry-heading"><button type="button" className="icon" aria-label="Voltar" onClick={onBack}><ArrowLeft size={20}/></button><div><h1>Buscar</h1><p className="sub">Encontre qualquer atendimento ou cadastro</p></div></div>
 <div className="global-search-input"><Search size={21}/><input aria-label="Pesquisa global" placeholder="Nome, placa, telefone, serviço ou OS" value={query} onChange={e=>{onQuery(e.target.value);setLimit(8)}} autoComplete="off" maxLength={160}/>{query&&<button type="button" aria-label="Limpar busca" onClick={()=>{onQuery('');setLimit(8)}}><X size={18}/></button>}</div>
 <div className="global-search-tabs">{([{kind:'all',label:'Todos'},...groups] as const).map(g=><button type="button" key={g.kind} className={filter===g.kind?'chosen':''} aria-pressed={filter===g.kind} onClick={()=>{setFilter(g.kind);setLimit(8)}}>{g.label}</button>)}</div>
 {sync.loading&&<p role="status" className="sub">Carregando cadastros… As ordens já estão disponíveis.</p>}{sync.error&&<div className="registry-error" role="alert">Não foi possível atualizar os cadastros. Resultados de cadastros podem estar incompletos.<button type="button" className="outline-action" onClick={()=>void sync.refresh(true)}><RefreshCw size={15}/> Atualizar</button></div>}
 {!query.trim()?<div className="studio-empty"><div className="studio-empty-icon"><Search size={26}/></div><h3>O que você procura?</h3><p>Digite o nome do cliente, placa, modelo, telefone, serviço ou número da OS. Os resultados aparecem automaticamente.</p></div>:<>
 <p className="sub search-count" role="status">{results.filter(h=>filter==='all'||h.kind===filter).length} resultado(s){sync.loading||sync.error?' · consulta parcial':''}</p>
 {groups.filter(g=>filter==='all'||g.kind===filter).map(({kind,label,I})=>{const hits=results.filter(h=>h.kind===kind);return hits.length?<div className="search-group" key={kind}><div className="section-title">{label}<small>{hits.length}</small></div>{hits.slice(0,limit).map(h=><button type="button" key={h.id} className="global-result" onClick={()=>onResult(h)}><span className="studio-registry-icon"><I size={20}/></span><span className="global-result-copy"><strong>{h.title}</strong><small>{h.subtitle}</small><small>{h.extra}</small>{h.kind==='order'&&<span className={'status s'+h.status}>{states[h.status??0]} · {money(h.cents??0)}</span>}</span><ChevronRight size={17}/></button>)}{hits.length>limit&&<button type="button" className="outline-action" onClick={()=>setLimit(n=>n+20)}>Mostrar mais resultados</button>}</div>:null})}
 {!results.some(h=>filter==='all'||h.kind===filter)&&<div className="studio-empty"><div className="studio-empty-icon"><Search size={26}/></div><h3>{sync.loading?'Buscando cadastros…':'Nenhum resultado encontrado'}</h3><p>Tente outro nome, telefone, placa ou serviço.</p></div>}</>}
 </section>
}
