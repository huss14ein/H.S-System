import {useState} from 'react';
import {useAuth} from '../../context/AuthContext';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {supabase} from '../../services/supabaseClient';
import ExactOrdinaryLotCacheRepairPanel from '../reconciliation/ExactOrdinaryLotCacheRepairPanel';
import MarketOrderSourceJournalPanel from './MarketOrderSourceJournalPanel';
import ReviewedMarketExecutionPanel from './ReviewedMarketExecutionPanel';
import BuySellDecisionSimulatorPanel from './BuySellDecisionSimulatorPanel';
import ReviewedTechnicalAnalysisPanel from './ReviewedTechnicalAnalysisPanel';
type Candidate = {source_id:string;anchor_id:string;mode:'apply'|'reverse';symbol:string;portfolio_name:string;anchor_date:string;state:'reviewed_source_current_cash_anchor_preview_required'};
const uuid=(x:unknown):x is string=>typeof x==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(x);
function valid(x:unknown):x is Candidate{const r=x as Candidate;return !!r&&uuid(r.source_id)&&uuid(r.anchor_id)&&['apply','reverse'].includes(r.mode)&&typeof r.symbol==='string'&&typeof r.portfolio_name==='string'&&typeof r.anchor_date==='string'&&/^\d{4}-\d{2}-\d{2}$/.test(r.anchor_date)&&r.state==='reviewed_source_current_cash_anchor_preview_required';}
const key=(c:Candidate)=>c.mode+':'+c.source_id+':'+c.anchor_id;
const jumps=[['Distribution / reinvestment review','reviewed-distributions'],['Current corporate action review','reviewed-corporate-actions'],['Retirement source allocation','reviewed-retirement'],['Dated valuation review','reviewed-dated-valuations']] as const;
export default function ReviewedInvestmentManagementPanel(){const auth=useAuth(),{maskSensitive}=usePrivacyMask();return auth.isAdmin&&auth.isApproved===true&&auth.user&&!maskSensitive?<OwnerManagement key={auth.user.id}/>:null;}
function OwnerManagement(){
 const {maskBalance}=usePrivacyMask();const [candidates,setCandidates]=useState<Candidate[]|null>(null),[selected,setSelected]=useState(''),[busy,setBusy]=useState(false),[status,setStatus]=useState('');
 const load=async()=>{if(!supabase||busy)return;setBusy(true);setSelected('');setCandidates(null);setStatus('');try{const {data,error}=await supabase.rpc('read_my_reviewed_investment_lot_candidates');if(error||data?.state!=='reviewed_investment_lot_candidates'||data.financial_posting!==false||data.aggregate_roi_authority!==false||!Array.isArray(data.candidates)||!data.candidates.every(valid)||new Set(data.candidates.map(key)).size!==data.candidates.length)throw Error();setCandidates(data.candidates);}catch{setStatus('Reviewed investment lot scopes unavailable. No unreviewed correction or financial posting enabled.');}finally{setBusy(false);}};
 const candidate=candidates?.find(c=>key(c)===selected);
 const jump=(id:string)=>{const el=document.getElementById(id);if(el){el.focus({preventScroll:true});el.scrollIntoView({block:'start'});}};
 return <section aria-label="Source-reviewed investment management" className="rounded-2xl border border-slate-200 bg-white p-4 space-y-4 min-w-0 break-words">
 <h2 className="font-semibold text-lg">Verified investment management</h2>
 <p className="text-sm">Manage individually reviewed source scopes even while aggregate valuation and ROI remain held. Each underlying action requires its own source review and guard. Unreviewed market entry and raw trade edits remain held; independently verified current native execution recording is separate below.</p>
 <div className="grid grid-cols-1 sm:grid-cols-2 gap-2">{jumps.map(([label,id])=><button key={id} type="button" className="btn-outline whitespace-normal" onClick={()=>jump(id)}>{label}</button>)}</div>
 <div className="border rounded-xl p-3 space-y-3 min-w-0">
 <h3 className="font-semibold">Reviewed ordinary lot correction</h3>
 <p className="text-sm">Only existing owned active exact source commits and matching current cash anchors are listed. A listed scope is a preview candidate, not approval; the original server preview and exact current-lot guard still decide whether correction is safe. No new cash, trade or holding quantity.</p>
 <button type="button" className="btn-outline" disabled={busy} onClick={()=>void load()}>Read reviewed lot scopes</button>
 {status&&<p role="status">{status}</p>}
 {candidates?.length===0&&<p>No current reviewed source/cash-anchor candidate. Existing investment records remain unchanged.</p>}
 {!!candidates?.length&&<label className="block text-sm">Reviewed source scope<select className="select-base w-full" value={selected} onChange={e=>setSelected(e.target.value)}><option value="">Choose a reviewed source and cash anchor</option>{candidates.map(c=><option key={key(c)} value={key(c)}>{maskBalance(c.portfolio_name)} · {maskBalance(c.symbol)} · {c.mode==='apply'?'Correct existing lots':'Review exact reversal'} · {c.anchor_date} · {maskBalance(c.anchor_id.slice(0,8))}</option>)}</select></label>}
 {candidate&&<ExactOrdinaryLotCacheRepairPanel key={key(candidate)} scopeLock={{mode:candidate.mode,source:candidate.source_id,anchor:candidate.anchor_id}}/>}
 </div><MarketOrderSourceJournalPanel/><ReviewedMarketExecutionPanel/><BuySellDecisionSimulatorPanel/><ReviewedTechnicalAnalysisPanel/></section>;
}
