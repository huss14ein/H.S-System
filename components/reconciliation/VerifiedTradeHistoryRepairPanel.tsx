import ExactClosedMonetaryCorrectionPanel from './ExactClosedMonetaryCorrectionPanel';
import React,{useContext,useState} from 'react';
import {AuthContext} from '../../context/AuthContext';
import {DataContext} from '../../context/DataContext';
import {supabase} from '../../services/supabaseClient';
import {useConfirmAction} from '../../hooks/useConfirmAction';
import {formatUnknownError} from '../../utils/formatUnknownError';
import ExactVerifiedRealizedPanel from './ExactVerifiedRealizedPanel';
import ExactExecutionEvidenceCommitPanel from './ExactExecutionEvidenceCommitPanel';
import ExactEquivalentGroupCommitPanel from './ExactEquivalentGroupCommitPanel';
import ExactNativeSarCommitPanel from './ExactNativeSarCommitPanel';
import ExactSplitSourcePanel from './ExactSplitSourcePanel';
import ExactSplitLedgerCorrectionPanel from './ExactSplitLedgerCorrectionPanel';
import ExactOrdinaryLotCacheRepairPanel from './ExactOrdinaryLotCacheRepairPanel';
import ExactCorporateCashSourcePanel from './ExactCorporateCashSourcePanel';
type Plan={p_id:string;p_account:string;p_portfolio:string;p_symbol:string;p_anchor:string;p_balance:number;p_before:Record<string,string>;p_events:unknown[];p_old_quantity:number;p_old_average:number;p_expected_quantity:number;p_expected_average:number;p_expected_cash_delta_usd:number};
type Audit={id:string;symbol:string;created_at:string;reversed_at:string|null;after_summary:{quantity:number;average:number;fifo_realized:number}};
const finite=(n:unknown)=>typeof n==='number'&&Number.isFinite(n);
const keys=['p_id','p_account','p_portfolio','p_symbol','p_anchor','p_balance','p_before','p_events','p_old_quantity','p_old_average','p_expected_quantity','p_expected_average','p_expected_cash_delta_usd'];
const isPlan=(x:unknown):x is Plan=>{
 if(!x||typeof x!=='object'||Array.isArray(x))return false;
 const p=x as Record<string,unknown>;
 return Object.keys(p).length===keys.length&&keys.every(k=>Object.prototype.hasOwnProperty.call(p,k))
 &&['p_id','p_account','p_portfolio','p_symbol','p_anchor'].every(k=>typeof p[k]==='string'&&String(p[k]).length>0)
 &&['p_balance','p_old_quantity','p_old_average','p_expected_quantity','p_expected_average','p_expected_cash_delta_usd'].every(k=>finite(p[k]))
 &&!!p.p_before&&typeof p.p_before==='object'&&!Array.isArray(p.p_before)&&Array.isArray(p.p_events)&&p.p_events.length>0;
};
const VerifiedTradeHistoryRepairPanel:React.FC=()=>{
 const ctx=useContext(DataContext),auth=useContext(AuthContext),confirm=useConfirmAction();
 const [raw,setRaw]=useState(''),[checked,setChecked]=useState(false),[plans,setPlans]=useState<Plan[]>([]),[busy,setBusy]=useState(false),[status,setStatus]=useState(''),[audits,setAudits]=useState<Audit[]>([]);
 const admin=String(auth?.userRole??'').toLowerCase()==='admin';
 const personalUsdPortfolios=(ctx?.data?.investments??[]).filter(p=>p.currency==='USD'&&!String(p.owner??'').trim()&&(ctx?.data?.accounts??[]).some(a=>a.id===p.accountId&&a.type==='Investment'&&a.currency==='SAR'&&!String(a.owner??'').trim())).map(p=>({id:p.id,name:p.name}));
 const refresh=async()=>{if(!supabase||!admin)return;const {data,error}=await supabase.from('verified_trade_history_repairs').select('id,symbol,created_at,reversed_at,after_summary').order('created_at',{ascending:false}).limit(100);if(error)throw error;setAudits((data??[]) as Audit[]);};
 const review=async()=>{
  if(!supabase||!admin||!checked||busy)return;setBusy(true);
  try{const p:unknown=JSON.parse(raw);
   if(!Array.isArray(p)||!p.length||p.length>25||!p.every(isPlan)||new Set(p.map(x=>x.p_symbol)).size!==p.length)throw Error('Invalid complete verified symbol plans.');
   if(p.some(x=>x.p_account!==p[0].p_account||x.p_portfolio!==p[0].p_portfolio||x.p_anchor!==p[0].p_anchor||x.p_balance!==p[0].p_balance))throw Error('Account, portfolio, and current anchor must be identical.');
   for(const x of p){
    const {data,error}=await supabase.rpc('preview_verified_usd_trade_history',{p_events:x.p_events});
    if(error)throw error;
    if(Number(data?.quantity)!==x.p_expected_quantity||Number(data?.average)!==x.p_expected_average)throw Error('Verified holding preview mismatch: '+x.p_symbol);
   }setPlans(p);setStatus('');
  }catch(e){setPlans([]);setStatus(formatUnknownError(e));}finally{setBusy(false);}
 };
 const apply=async()=>{
  if(!supabase||!admin||!plans.length||busy)return;
  if(!await confirm({title:'Apply independently verified trade history?',message:'All reviewed symbols are repaired together or rolled back. Original trades, lots and holdings remain in the private audit. Current cash and economic capital are unchanged.',details:plans.map(p=>p.p_symbol+': '+p.p_old_quantity+' → '+p.p_expected_quantity+'; WAC '+p.p_old_average+' → '+p.p_expected_average),confirmLabel:'Apply verified trade repairs'}))return;
  setBusy(true);try{const {data,error}=await supabase.rpc('apply_verified_trade_history_batch',{p_plans:plans});if(error)throw error;if(!data?.ok||Number(data.cash_delta)!==0||data.results?.length!==plans.length)throw Error('Trade repair result not verified.');
   setStatus('Verified trade history applied. Current cash and economic capital unchanged.');setRaw('');setChecked(false);setPlans([]);await ctx?.refreshData();await refresh();
  }catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}
 };
 const reverse=async(id:string)=>{
  if(!supabase||!admin||busy)return;
  if(!await confirm({title:'Reverse verified symbol repair?',message:'Reversal stops if the holding, lots or trade history changed after the repair. Current cash and economic capital remain unchanged.',variant:'danger',confirmLabel:'Reverse verified trade repair'}))return;
  setBusy(true);try{const {data,error}=await supabase.rpc('reverse_verified_trade_history_repair',{p_id:id});if(error)throw error;if(!data?.ok||Number(data.cash_delta)!==0)throw Error('Reversal result not verified.');setStatus('Verified trade repair reversed.');await ctx?.refreshData();await refresh();}catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}
 };
 if(!admin)return null;
 return <details className="border rounded p-3" onToggle={e=>{if(e.currentTarget.open)void refresh().catch(x=>setStatus(formatUnknownError(x)));}}>
 <summary className="font-medium text-sm">Repair independently verified trade history</summary>
 <ExactVerifiedRealizedPanel portfolios={personalUsdPortfolios}/>
 <ExactExecutionEvidenceCommitPanel/>
 <ExactEquivalentGroupCommitPanel/>
 <ExactNativeSarCommitPanel/>
 <ExactSplitSourcePanel/>
 <ExactSplitLedgerCorrectionPanel/>
 <ExactOrdinaryLotCacheRepairPanel/>
 <ExactCorporateCashSourcePanel/>
 <ExactClosedMonetaryCorrectionPanel/>
 <p className="text-xs">Use complete broker execution history only, with an independently matched current cash anchor and private backup. No inferred trades or corporate actions.</p>
 <label className="block text-xs">Load verified JSON plan (not statement)<input type="file" accept=".json,application/json" disabled={busy} onChange={e=>{const f=e.target.files?.[0];if(!f)return;if(f.size>500000){setStatus('Verified plan exceeds size limit.');return;}void f.text().then(t=>{setRaw(t);setChecked(false);setPlans([]);setStatus('');}).catch(x=>setStatus(formatUnknownError(x)));}}/></label>
 <label className="block text-xs">Verified trade repair plans (JSON)<textarea className="input-base w-full min-h-24" disabled={busy} value={raw} onChange={e=>{setRaw(e.target.value);setPlans([]);setChecked(false);setStatus('');}}/></label>
 <label className="block text-xs"><input type="checkbox" checked={checked} disabled={busy} onChange={e=>{setChecked(e.target.checked);setPlans([]);}}/> I verified the full statement history, each trade and current holdings, and made a private backup.</label>
 <button className="btn-secondary" type="button" disabled={!checked||!raw||busy||!!plans.length} onClick={()=>void review()}>Review verified trade repairs</button>
 {plans.length>0&&<div className="text-sm">{plans.map(p=><p key={p.p_id}>{p.p_symbol}: {p.p_old_quantity} → {p.p_expected_quantity}; average {p.p_old_average} → {p.p_expected_average} USD</p>)}<button className="btn-primary" type="button" disabled={busy} onClick={()=>void apply()}>Apply reviewed trade repairs</button></div>}
 {audits.map(a=><p key={a.id} className="text-xs">{a.symbol} · {a.after_summary.quantity} · average {a.after_summary.average} · {a.reversed_at?'Reversed':'Applied'} {!a.reversed_at&&<button className="text-rose-700" type="button" disabled={busy} onClick={()=>void reverse(a.id)}>Reverse verified symbol repair</button>}</p>)}
 {status&&<p role="status" className="text-xs">{status}</p>}
 </details>;
};
export default VerifiedTradeHistoryRepairPanel;
