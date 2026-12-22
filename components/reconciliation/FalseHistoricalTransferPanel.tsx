import React,{useContext,useMemo,useState} from 'react';
import {DataContext} from '../../context/DataContext';
import {AuthContext} from '../../context/AuthContext';
import {supabase} from '../../services/supabaseClient';
import {useConfirmAction} from '../../hooks/useConfirmAction';
import {formatUnknownError} from '../../utils/formatUnknownError';
import {matchedTransferAnchors,validateHistoricalTransferSelection} from '../../services/reconciliation/historicalTransferRestoration';
import {isPersonalWealth} from '../../utils/wealthScope';

type Plan={p_id:string;p_investment_id:string;p_bank_id:string;p_portfolio_id:string;p_investment_anchor:string;p_bank_anchor:string;
 p_investment_balance:number;p_bank_balance:number;p_investment_row:string;p_bank_row:string;p_investment_updated_at:string;p_bank_updated_at:string;
 p_original_date:string;p_amount:number;p_currency:string;p_broker_hash:string;p_bank_hash:string;p_reason:string};
type Audit={id:string;original_date:string;bank_basis_date:string;amount:number;currency:string;reversed_at:string|null};
const FalseHistoricalTransferPanel:React.FC=()=>{
 const ctx=useContext(DataContext),auth=useContext(AuthContext),confirm=useConfirmAction();
 const canUse=String(auth?.userRole??'').toLowerCase()==='admin',data=ctx?.data;
 const anchors=useMemo(()=>matchedTransferAnchors(data?.accounts??[],data?.reconciliationAdjustments??[]),[data]);
 const [form,setForm]=useState({inv:'',bank:'',date:'',amount:'',brokerHash:'',bankHash:'',reason:'',investmentRow:'',bankRow:'',verified:false});
 const [plan,setPlan]=useState<Plan|null>(null),[status,setStatus]=useState(''),[busy,setBusy]=useState(false),[audits,setAudits]=useState<Audit[]>([]);
 const edit=(changes:Partial<typeof form>)=>{setForm(f=>({...f,...changes}));setPlan(null);setStatus('');};
 const i=anchors.find(a=>a.account.id===form.inv),b=anchors.find(a=>a.account.id===form.bank);
 const investRows=(data?.investmentTransactions??[]).filter(t=>t.accountId===form.inv&&t.type==='withdrawal'&&t.symbol==='CASH'&&t.date.slice(0,10)===form.date&&Number(t.total)===Number(form.amount)&&!t.note&&!t.idempotencyKey&&!t.linkedCashAccountId);
 const bankRows=(data?.transactions??[]).filter(t=>t.accountId===form.bank&&t.type==='income'&&t.category==='Transfer'&&t.status==='Approved'&&t.transferRole==='principal_in'&&t.date.slice(0,10)===form.date&&Number(t.amount)===Number(form.amount)&&!t.budgetCategory&&!t.note);
 const readAudit=async()=>{
  if(!supabase||!canUse)return;
  const {data:rows,error}=await supabase.from('historical_false_transfer_reclassifications').select('id,original_date,bank_basis_date,amount,currency,reversed_at').order('created_at',{ascending:false}).limit(200);
  if(error){setStatus(formatUnknownError(error));return;}setAudits((rows??[]) as Audit[]);
 };
 const review=async()=>{
  if(!supabase||!canUse||busy)return;
  try{
   if(!form.verified||form.reason.trim().length<12)throw Error('Both independent statements and the non-economic original correction must be verified.');
   const v=investRows.find(t=>t.id===form.investmentRow),t=bankRows.find(t=>t.id===form.bankRow);
   const portfolio=data?.investments.find(p=>p.id===v?.portfolioId&&isPersonalWealth(p));
   if(!i||!b||!v||!t||!portfolio||i.account.type!=='Investment'||!['Checking','Savings'].includes(b.account.type))throw Error('Choose both exact original entries and matched accounts.');
   const base=validateHistoricalTransferSelection({debit:i,credit:b,debitDate:form.date,creditDate:form.date,debitHash:form.brokerHash,creditHash:form.bankHash,amount:form.amount,portfolio,bothSourcesVerified:true});
   setBusy(true);
   const [iv,bk]=await Promise.all([supabase.from('investment_transactions').select('id,date,type,total,currency,updated_at').eq('id',v.id).maybeSingle(),supabase.from('transactions').select('id,date,type,amount,category,updated_at').eq('id',t.id).maybeSingle()]);
   if(iv.error||bk.error)throw Error('Unable to verify the current original rows.');
   if(!iv.data?.updated_at||!bk.data?.updated_at||iv.data.date!==form.date||bk.data.date!==form.date||iv.data.type!=='withdrawal'||bk.data.type!=='income'||bk.data.category!=='Transfer'||Number(iv.data.total)!==base.p_amount||Number(bk.data.amount)!==base.p_amount||iv.data.currency!==base.p_currency)throw Error('Original rows changed; refresh and review again.');
   setPlan({p_id:crypto.randomUUID(),p_investment_id:i.account.id,p_bank_id:b.account.id,p_portfolio_id:portfolio.id,
    p_investment_anchor:i.anchor.id,p_bank_anchor:b.anchor.id,p_investment_balance:Number(i.account.balance),p_bank_balance:Number(b.account.balance),
    p_investment_row:v.id,p_bank_row:t.id,p_investment_updated_at:iv.data.updated_at,p_bank_updated_at:bk.data.updated_at,p_original_date:form.date,p_amount:base.p_amount,p_currency:base.p_currency,p_broker_hash:form.brokerHash,p_bank_hash:form.bankHash,p_reason:form.reason.trim()});setStatus('');
  }catch(e){setPlan(null);setStatus(formatUnknownError(e));}finally{setBusy(false);}
 };
 const apply=async()=>{
  if(!canUse||!supabase||!plan||busy)return;
  const ok=await confirm({title:'Reclassify the verified false transfer?',message:'The original withdrawal and bank credit were not external cash movements. Keep their row IDs and cash amounts, mark them as non-economic corrections, preserve both current balances, and retain the original records in a reversible audit.',details:[plan.p_original_date,plan.p_amount+' '+plan.p_currency],confirmLabel:'Reclassify verified pair'});
  if(!ok)return;setBusy(true);
  try{const {data:r,error}=await supabase.rpc('reclassify_false_historical_transfer',plan);if(error)throw error;
   if(!r?.ok||Number(r.cash_delta)!==0)throw Error('Reclassification outcome not verified.');
   setStatus('False transfer reclassified; both current balances unchanged.');setPlan(null);setForm(f=>({...f,verified:false,investmentRow:'',bankRow:'',brokerHash:'',bankHash:''}));await ctx?.refreshData();await readAudit();
  }catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}
 };
 const reverse=async(id:string)=>{
  if(!canUse||!supabase||busy)return;
  if(!await confirm({title:'Reverse the complete false transfer reclassification?',message:'Restore both original records with their original fields, preserving current cash. Audit remains available.',variant:'danger',confirmLabel:'Reverse reclassification'}))return;
  setBusy(true);
  try{const {data:r,error}=await supabase.rpc('reverse_false_historical_transfer',{p_id:id});if(error)throw error;if(!r?.ok||Number(r.cash_delta)!==0)throw Error('Reversal outcome not verified.');setStatus('Original pair restored; both current balances unchanged.');await ctx?.refreshData();await readAudit();}catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}
 };
 if(!canUse)return null;
 return <details className="border rounded p-3" onToggle={e=>{if(e.currentTarget.open)void readAudit();}}>
  <summary className="font-medium text-sm">Reclassify verified false historical transfer</summary>
  <p className="text-xs text-slate-600 my-2">Only use when both independently verified statements prove the recorded transfer did not occur, and the two records are identified as a prior balance correction. Never upload statement content or personal identifiers.</p>
  <div className="grid grid-cols-1 md:grid-cols-2 gap-2">
   <label className="block text-xs">Investment account<select className="input-base w-full" disabled={busy} value={form.inv} onChange={e=>edit({inv:e.target.value,investmentRow:'',verified:false})}><option value="">Choose matched investment account</option>{anchors.filter(a=>a.account.type==='Investment').map(a=><option key={a.account.id} value={a.account.id}>{a.account.name} · {a.account.balance}</option>)}</select></label>
   <label className="block text-xs">Bank account<select className="input-base w-full" disabled={busy} value={form.bank} onChange={e=>edit({bank:e.target.value,bankRow:'',verified:false})}><option value="">Choose matched bank account</option>{anchors.filter(a=>['Checking','Savings'].includes(a.account.type)).map(a=><option key={a.account.id} value={a.account.id}>{a.account.name} · {a.account.balance}</option>)}</select></label>
   <label className="block text-xs">Original recorded date<input className="input-base w-full" type="date" disabled={busy} value={form.date} onChange={e=>edit({date:e.target.value,investmentRow:'',bankRow:'',verified:false})}/></label>
   <label className="block text-xs">Recorded principal amount<input className="input-base w-full" type="number" step="0.01" min="0.01" disabled={busy} value={form.amount} onChange={e=>edit({amount:e.target.value,investmentRow:'',bankRow:'',verified:false})}/></label>
   <label className="block text-xs">Original investment withdrawal<select className="input-base w-full" disabled={busy} value={form.investmentRow} onChange={e=>edit({investmentRow:e.target.value,verified:false})}><option value="">Choose exact recorded withdrawal</option>{investRows.map(t=><option key={t.id} value={t.id}>{t.date} · {t.total} {t.currency}</option>)}</select></label>
   <label className="block text-xs">Original bank receipt<select className="input-base w-full" disabled={busy} value={form.bankRow} onChange={e=>edit({bankRow:e.target.value,verified:false})}><option value="">Choose exact recorded receipt</option>{bankRows.map(t=><option key={t.id} value={t.id}>{t.date} · {t.description} · {t.amount}</option>)}</select></label>
   <label className="block text-xs">Broker statement evidence hash<input className="input-base w-full" disabled={busy} value={form.brokerHash} onChange={e=>edit({brokerHash:e.target.value,verified:false})}/></label>
   <label className="block text-xs">Bank statement evidence hash<input className="input-base w-full" disabled={busy} value={form.bankHash} onChange={e=>edit({bankHash:e.target.value,verified:false})}/></label>
  </div>
  <label className="block text-xs mt-2">Verified reason<textarea className="input-base w-full" disabled={busy} value={form.reason} onChange={e=>edit({reason:e.target.value,verified:false})}/></label>
  <label className="block text-xs my-2"><input type="checkbox" checked={form.verified} disabled={busy} onChange={e=>edit({verified:e.target.checked})}/> Both statements and the original balance correction were independently verified.</label>
  <button type="button" className="btn-secondary" disabled={busy||!form.verified||!!plan} onClick={()=>void review()}>Review false transfer pair</button>
  {plan&&<div className="border rounded p-2 mt-2 text-sm"><p>{form.date} · {plan.p_amount} {plan.p_currency} · Not economic capital or receipt.</p><p>Keep both original IDs. Current balances unchanged.</p><button type="button" className="btn-primary" disabled={busy} onClick={()=>void apply()}>Apply verified reclassification</button></div>}
  <div className="mt-4 text-xs"><button type="button" className="btn-secondary" disabled={busy} onClick={()=>void readAudit()}>Refresh false-transfer audit</button>{audits.map(a=><p key={a.id}>{a.original_date} · {a.amount} {a.currency} · {a.reversed_at?'Reversed':'Applied'} {!a.reversed_at&&<button type="button" className="text-rose-700 ml-1" disabled={busy} onClick={()=>void reverse(a.id)}>Reverse false-transfer pair</button>}</p>)}</div>
  {status&&<p role="status" className="text-xs mt-2">{status}</p>}
 </details>;
};
export default FalseHistoricalTransferPanel;

