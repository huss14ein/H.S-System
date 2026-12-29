import StockResearchIntelligencePanel from './StockResearchIntelligencePanel';
import RecoveryExitScenarioPanel from './RecoveryExitScenarioPanel';
import {useContext,useMemo,useState} from 'react';
import {AuthContext} from '../../context/AuthContext';
import {DataContext} from '../../context/DataContext';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {recordedInvestmentWorkspace,recordedPositionHistory,type RecordedHolding} from '../../services/recordedInvestmentWorkspace';
import TargetAverageScenarioPanel from './TargetAverageScenarioPanel';
import Modal from '../Modal';
import type {InvestmentPortfolio,InvestmentTransaction} from '../../types';
const fmt=(x:unknown)=>typeof x==='number'&&Number.isFinite(x)?new Intl.NumberFormat('en-US',{maximumFractionDigits:8}).format(x):'Unavailable';
const wholeShare=(h:RecordedHolding)=>h.currency!==null&&['Stock','ETF','REIT'].includes(h.holding.assetClass??'')&&h.holding.holdingType!=='manual_fund';
export default function SourceRecordedHoldingWorkspace({history=false}:{history?:boolean}){
 const auth=useContext(AuthContext),ctx=useContext(DataContext),{maskSensitive}=usePrivacyMask(),uid=auth?.user?.id;
 if(!uid||auth?.isAdmin!==true||auth.isApproved!==true||maskSensitive)return null;
 if(!ctx||ctx.loading||ctx.isBackgroundSyncing)return <section id="recorded-holdings" aria-label="Recorded holdings workspace" className="section-card p-4"><p>Recorded portfolio refresh pending; no previous owner data displayed.</p></section>;
 return <Workspace key={uid} uid={uid} portfolios={ctx.data.investments??[]} transactions={ctx.data.investmentTransactions??[]} history={history}/>;
}
function Workspace({uid,portfolios,transactions,history}:{uid:string;portfolios:InvestmentPortfolio[];transactions:InvestmentTransaction[];history:boolean}){
 const positions=useMemo(()=>recordedInvestmentWorkspace(portfolios,uid),[portfolios,uid]),[search,setSearch]=useState(''),[portfolio,setPortfolio]=useState(''),[selected,setSelected]=useState(''),[includeZero,setIncludeZero]=useState(false);
 const options=[...new Map(positions.map(p=>[p.portfolioId,p.portfolioName])).entries()];
 const visible=positions.filter(p=>(includeZero||p.holding.quantity>0)&&(!portfolio||p.portfolioId===portfolio)&&(!search||[p.holding.symbol,p.holding.name??'',p.portfolioName].some(s=>s.toLowerCase().includes(search.trim().toLowerCase()))));
 const item=positions.find(p=>p.key===selected);
 return <section id="recorded-holdings" tabIndex={-1} aria-label="Recorded holdings workspace" className="section-card p-4 space-y-4 min-w-0">
 <header><h2 className="text-xl font-semibold">{history?'Recorded holding execution history':'Your recorded portfolios and holdings'}</h2><p className="text-sm text-slate-600">Book references only, not verified market prices, source quantity certification, current value, realized profit or consolidated ROI. Review provider evidence separately.</p></header>
 <div className="grid grid-cols-1 sm:grid-cols-2 gap-2"><label className="block text-sm font-medium">Find a holding<input className="input-base w-full" placeholder="Symbol or company" value={search} onChange={e=>setSearch(e.target.value)}/></label><label className="block text-sm font-medium">Portfolio<select className="input-base w-full" value={portfolio} onChange={e=>setPortfolio(e.target.value)}><option value="">All your recorded portfolios</option>{options.map(([id,name])=><option key={id} value={id}>{name}</option>)}</select></label></div>
 <label className="flex items-center gap-2 text-sm"><input type="checkbox" checked={includeZero} onChange={e=>setIncludeZero(e.target.checked)}/>Include zero-quantity recorded positions</label>
 <p className="text-xs text-slate-600">{visible.length} visible recorded positions. Select one to view details and explicitly linked history.</p>
 {!visible.length?<p>No safely scoped recorded positions match.</p>:<div className="grid grid-cols-1 sm:grid-cols-2 xl:grid-cols-3 gap-3">{visible.map(p=><button key={p.key} type="button" onClick={()=>setSelected(p.key)} className="rounded-xl border border-slate-200 bg-white p-3 min-w-0 text-left hover:border-blue-600 focus-visible:ring-2 focus-visible:ring-blue-600" aria-label={'Open recorded holding '+p.holding.symbol+' in '+p.portfolioName}><div className="flex justify-between gap-2"><strong className="break-words min-w-0">{p.holding.symbol}</strong><span className="text-xs text-blue-700">Details ›</span></div><p className="text-sm truncate">{p.holding.name??p.holding.symbol}</p><p className="text-xs text-slate-600 break-words">{p.portfolioName} · {p.currency??'Currency unavailable'}</p><p className="mt-2 text-sm">Recorded quantity <strong>{fmt(p.holding.quantity)}</strong></p><p className="text-sm">Recorded average <strong>{p.currency?fmt(p.holding.avgCost)+' '+p.currency:'Unavailable'}</strong></p></button>)}</div>}
 {item&&<Modal isOpen onClose={()=>setSelected('')} title={item.holding.symbol+' · Recorded position'} maxWidthClass="max-w-4xl" containedScroll><RecordedDetails key={item.key} item={item} uid={uid} transactions={transactions} positions={positions}/></Modal>}
 </section>;
}
function RecordedDetails({item,uid,transactions,positions}:{item:RecordedHolding;uid:string;transactions:InvestmentTransaction[];positions:RecordedHolding[]}){
 const h=item.holding,history=recordedPositionHistory(item,uid,transactions,positions),[type,setType]=useState('all'),[limit,setLimit]=useState(20);
 const rows=history.rows.filter(t=>type==='all'||t.type===type);
 return <div className="space-y-4 min-w-0"><div className="rounded-xl bg-amber-50 text-amber-950 p-3 text-sm"><strong>Recorded book details, not verified source market data</strong><p>Portfolio {item.portfolioName} · {item.currency??'Currency unavailable'}. Current price, value and ROI remain unavailable until independent source coverage is complete.</p></div>
 <div className="grid grid-cols-1 sm:grid-cols-3 gap-2">{[['Recorded quantity',fmt(h.quantity)],['Recorded average cost',item.currency?fmt(h.avgCost)+' '+item.currency:'Unavailable'],['Recorded acquisition date',h.acquisitionDate??'Unavailable']].map(([l,v])=><div key={l} className="rounded-xl border p-3 min-w-0"><p className="text-xs text-slate-600">{l}</p><strong className="break-words">{v}</strong></div>)}</div>
 {wholeShare(item)&&<TargetAverageScenarioPanel symbol={h.symbol} currency={item.currency!} quantity={h.quantity} average={h.avgCost} reference="Editable recorded book reference only; not an independently reconciled cost basis."/>}
 {wholeShare(item)&&<RecoveryExitScenarioPanel symbol={h.symbol} currency={item.currency!} quantity={h.quantity} average={h.avgCost} reference="Editable recorded book reference only; confirm current cost basis before assessing execution."/>}
 {h.assetClass==='Stock'&&item.currency&&h.holdingType!=='manual_fund'&&<StockResearchIntelligencePanel key={item.key} symbol={h.symbol} currency={item.currency} quantity={h.quantity} average={h.avgCost}/>}
 <section className="space-y-2" aria-label="Explicitly linked recorded executions"><h3 className="font-semibold">Recorded execution history</h3><p className="text-xs text-slate-600">Only your rows explicitly linked to this portfolio, account and symbol. {history.unlinkedCount} unlinked and {history.ambiguousCount} ambiguous rows excluded. No inferred dates, fees, settlement or FIFO result.</p><label className="block text-sm">Execution type<select className="input-base w-full" value={type} onChange={e=>{setType(e.target.value);setLimit(20)}}>{['all','buy','sell','dividend','dividend_reversal','fee','vat','deposit','withdrawal'].map(t=><option key={t}>{t}</option>)}</select></label>
 {rows.slice(0,limit).map(t=><article key={t.id} className="rounded-lg border p-3 text-sm"><div className="flex justify-between"><strong className="capitalize">{t.type}</strong><span>{t.date.slice(0,10)}</span></div><p>Quantity {fmt(t.quantity)} · price {t.currency?fmt(t.price)+' '+t.currency:'Currency unavailable'}</p><p>Recorded total {t.currency?fmt(t.total)+' '+t.currency:'Unavailable'} · recorded fee {t.currency&&t.fees!=null?fmt(t.fees)+' '+t.currency:'Unavailable'}</p></article>)}{!rows.length&&<p>No explicitly linked records in this selection.</p>}{rows.length>limit&&<button type="button" className="btn-outline" onClick={()=>setLimit(n=>n+20)}>Show more ({rows.length-limit} remaining)</button>}
 </section></div>;
}
