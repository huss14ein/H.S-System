import StockResearchIntelligencePanel from './StockResearchIntelligencePanel';
import {useState,useContext} from 'react';
import {AuthContext} from '../../context/AuthContext';
import {usePrivacyMask} from '../../context/PrivacyContext';
import Modal from '../Modal';
import TargetAverageScenarioPanel from './TargetAverageScenarioPanel';
import RecoveryExitScenarioPanel from './RecoveryExitScenarioPanel';
type Props={label:string;symbol:string;observedAt:string;currency:'SAR'|'USD';quantity:unknown;average:unknown;price:unknown;value:unknown;cost:unknown;unrealized?:unknown;bookQuantity?:unknown;allowEquityScenario?:boolean;allowStockResearch?:boolean};
const exact=(s:unknown)=>typeof s==='string'&&/^-?\d{1,20}(\.\d{1,18})?$/.test(s)?s:'Unavailable';
export default function SourcePositionObservationDetails(p:Props){
 const auth=useContext(AuthContext),{maskSensitive}=usePrivacyMask();
 if(!auth?.isAdmin||auth.isApproved!==true||maskSensitive)return null;
 return <Details key={p.symbol+':'+p.observedAt} {...p}/>;
}
function Details(p:Props){
 const [open,setOpen]=useState(false),q=exact(p.quantity),a=exact(p.average),reference='Provider observation '+p.observedAt+' (not live market time); editable scenario, not FIFO or order authority.';
 return <><button type="button" className="btn-outline text-sm" onClick={()=>setOpen(true)} aria-label={'Open source position '+p.symbol}>Open source position details</button>
 <Modal isOpen={open} onClose={()=>setOpen(false)} title={p.symbol+' · Provider observation'} maxWidthClass="max-w-4xl" containedScroll>
 <div className="space-y-4"><header><h3 className="font-semibold break-words">{p.label}</h3><p className="text-sm text-slate-600">Provider observation: {p.observedAt}. Values are native dated evidence only, not current market quotes, lifetime ROI or a new booking.</p></header>
 <div className="grid grid-cols-1 sm:grid-cols-2 xl:grid-cols-3 gap-2">{[['Provider units',q],['Provider displayed average',a==='Unavailable'?a:a+' '+p.currency],['Provider price',exact(p.price)==='Unavailable'?'Unavailable':exact(p.price)+' '+p.currency],['Provider mark',exact(p.value)==='Unavailable'?'Unavailable':exact(p.value)+' '+p.currency],['Provider reported cost',exact(p.cost)==='Unavailable'?'Unavailable':exact(p.cost)+' '+p.currency],['Provider open P/L',exact(p.unrealized)==='Unavailable'?'Unavailable':exact(p.unrealized)+' '+p.currency],['Separate book units',exact(p.bookQuantity)]].map(([label,value])=><article key={label} className="rounded-xl border p-3"><p className="text-xs text-slate-600">{label}</p><strong className="break-words">{value}</strong></article>)}</div>
 {p.allowEquityScenario&&q!=='Unavailable'&&a!=='Unavailable'&&<><TargetAverageScenarioPanel symbol={p.symbol} currency={p.currency} quantity={q} average={a} reference={reference}/><RecoveryExitScenarioPanel symbol={p.symbol} currency={p.currency} quantity={q} average={a} reference={reference}/></>}
 {p.allowStockResearch&&<StockResearchIntelligencePanel symbol={p.symbol} currency={p.currency}/>}
 <p className="text-sm text-slate-600">No automatic cash or quantity changes. Only source-proven positions are presented; original trade and cash history remain separate.</p></div>
 </Modal></>;
}
