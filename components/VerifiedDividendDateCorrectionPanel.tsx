import React,{useContext,useState} from 'react';
import {AuthContext} from '../context/AuthContext';
import {DataContext} from '../context/DataContext';
import {supabase} from '../services/supabaseClient';
import {useConfirmAction} from '../hooks/useConfirmAction';
import {appCalendarTodayYmd} from '../services/reconciliation/constants';
import {parseVerifiedDividendDatePlan,type DividendDatePlan} from '../services/verifiedDividendDatePlan';
import {formatUnknownError} from '../utils/formatUnknownError';

const VerifiedDividendDateCorrectionPanel:React.FC=()=>{
 const auth=useContext(AuthContext),ctx=useContext(DataContext),confirm=useConfirmAction();
 const admin=String(auth?.userRole??'').toLowerCase()==='admin'&&!!auth?.user?.id;
 const uid=auth?.user?.id;
 const [plan,setPlan]=useState<DividendDatePlan|null>(null),[reviewed,setReviewed]=useState(false),[checked,setChecked]=useState(false),[busy,setBusy]=useState(false),[status,setStatus]=useState(''),[scope,setScope]=useState('');
 const load=async(file:File)=>{
  setPlan(null);setReviewed(false);setChecked(false);setStatus('');setScope('');
  if(file.size>500000){setStatus('Reviewed plan exceeds size limit.');return;}
  setBusy(true);try{setPlan(parseVerifiedDividendDatePlan(await file.text(),appCalendarTodayYmd()));}catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}
 };
 const review=async()=>{
  if(!supabase||!admin||!uid||!plan||!checked||busy)return;
  setReviewed(false);setBusy(true);setStatus('');
  try{
   const today=appCalendarTodayYmd(),p=plan;
   // Server-side exact equality filters retain decimal and timestamp precision.
   const account=await supabase.from('accounts').select('id,name').eq('user_id',uid).eq('id',p.p_account).eq('type','Investment').eq('currency','SAR').is('owner',null).eq('balance',p.p_balance).maybeSingle();
   if(account.error||!account.data)throw Error('Owned account or exact current cash mismatch.');
   const portfolio=await supabase.from('investment_portfolios').select('id,name').eq('user_id',uid).eq('id',p.p_portfolio).eq('account_id',p.p_account).is('owner',null).maybeSingle();
   if(portfolio.error||!portfolio.data)throw Error('Owned personal portfolio mismatch.');
   const anchor=await supabase.from('reconciliation_adjustments').select('id').eq('user_id',uid).eq('id',p.p_anchor).eq('entity_id',p.p_account).eq('entity_type','account').eq('mechanism','reconcile_balance').in('status',['applied','noop']).eq('effective_date',today).eq('actual_value',p.p_balance).is('reversed_by_adjustment_id',null).maybeSingle();
   if(anchor.error||!anchor.data)throw Error('Exact same-day cash anchor missing.');
   const periods=[...new Set([today.slice(0,7),...p.p_rows.flatMap(r=>[r.old_date.slice(0,7),r.posted_date.slice(0,7)])])];
   const locks=await supabase.from('period_locks').select('year_month').eq('user_id',uid).in('year_month',periods);
   if(locks.error||!locks.data||locks.data.length)throw Error('Historical or current accounting period locked.');
   for(const r of p.p_rows){
    let q=supabase.from('investment_transactions').select('id').eq('user_id',uid).eq('id',r.id).eq('account_id',p.p_account).eq('portfolio_id',p.p_portfolio).eq('type','dividend').eq('date',r.old_date).eq('symbol',r.symbol).eq('currency',r.currency).eq('total',r.amount).eq('quantity','0').eq('price','0').eq('updated_at',r.expected_updated_at);
    for(const col of ['note','idempotency_key','linked_cash_account_id','historical_dividend_restoration_id','historical_transfer_restoration_id','historical_external_contribution_id','historical_false_transfer_reclassification_id','reconciliation_adjustment_id','verified_trade_history_repair_id','verified_source_hash'])q=q.is(col,null);
    const row=await q.maybeSingle();
    if(row.error||!row.data)throw Error('Exact current ledger row mismatch: '+r.symbol+'. No change made.');
   }
   setScope(String(account.data.name)+' · '+String(portfolio.data.name));setReviewed(true);setStatus('Read-only preview passed. Server repeats all checks atomically on apply.');
  }catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}
 };
 const apply=async()=>{
  if(!supabase||!admin||!uid||!plan||!reviewed||!checked||busy)return;
  setBusy(true);
  try{
   if(!await confirm({title:'Apply reviewed dividend date corrections?',message:'Only posting dates and audit metadata change. Cash, economic capital, quantities, currencies and amounts are unchanged. The complete batch is atomic; no reversal is automatic.',details:plan.p_rows.map(r=>r.symbol+': '+r.old_date+' → '+r.posted_date+' · '+r.amount+' '+r.currency),confirmLabel:'Apply exact dividend dates'}))return;
   const {data,error}=await supabase.rpc('apply_verified_dividend_posting_dates',plan);
   if(error)throw error;
   if(data?.ok!==true||data?.cash_delta!==0||data?.rows!==plan.p_rows.length)throw Error('Result not verified. Keep the same reviewed batch and verify before retrying.');
   setPlan(null);setReviewed(false);setChecked(false);setStatus(data.already_applied?'Batch already corrected; no duplicate rows.':'Verified dividend dates corrected. Cash, capital and holdings unchanged.');
   try{await ctx?.refreshData();}catch{setStatus('Verified correction committed. Refresh the ledger to display the corrected dates.');}
  }catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}
 };
 if(!admin)return null;
 return <details className="border rounded p-3 mt-3">
  <summary className="text-sm font-medium">Correct verified dividend posting dates</summary>
  <p className="text-xs my-2">Load only the independently reviewed date-only JSON plan; never upload a bank statement. The file is read locally. The existing signed-in account checks the exact rows before applying.</p>
  <label className="block text-xs">Load reviewed date-only JSON plan<input type="file" accept=".json,application/json" disabled={busy} onChange={e=>{const f=e.target.files?.[0];e.target.value='';if(f)void load(f);}}/></label>
  {plan&&<div className="text-xs mt-2">
   <p>{plan.p_rows.length} verified date corrections · cash remains {plan.p_balance} SAR · capital change 0 (server checked on apply)</p>
   <ul className="mt-2 space-y-1">{plan.p_rows.map(r=><li key={r.id}>{r.symbol}: {r.old_date} → {r.posted_date} · {r.amount} {r.currency} unchanged</li>)}</ul>
   <label className="block my-2"><input type="checkbox" checked={checked} disabled={busy} onChange={e=>{setChecked(e.target.checked);setReviewed(false);}}/> I verified the source dates, exact amounts and private backup.</label>
   <button className="btn-secondary" type="button" disabled={!checked||reviewed||busy} onClick={()=>void review()}>Preview exact dividend dates</button>
   {reviewed&&<p>{scope}</p>}
   {reviewed&&<button className="btn-primary ml-2" type="button" disabled={busy||!checked} onClick={()=>void apply()}>Apply reviewed date corrections</button>}
  </div>}
  {status&&<p className="text-xs mt-2" role="status">{status}</p>}
 </details>;
};
export default VerifiedDividendDateCorrectionPanel;
