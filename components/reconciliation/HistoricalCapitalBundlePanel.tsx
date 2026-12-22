import React,{useContext,useMemo,useState} from 'react';
import {DataContext} from '../../context/DataContext';
import {AuthContext} from '../../context/AuthContext';
import {supabase} from '../../services/supabaseClient';
import {useConfirmAction} from '../../hooks/useConfirmAction';
import {formatUnknownError} from '../../utils/formatUnknownError';
import {matchedTransferAnchors} from '../../services/reconciliation/historicalTransferRestoration';

type Obj=Record<string,unknown>;
type Bundle={p_bundle_id:string;p_expected_before:number;p_expected_after:number;p_existing_debit:Obj;p_missing_transfer:Obj;p_false_transfer:Obj};
type Audit={id:string;before_capital:number;after_capital:number;currency:string;reversed_at:string|null};
const commonKeys='p_id p_debit_account p_credit_account p_debit_anchor p_credit_anchor p_debit_balance p_credit_balance p_debit_date p_credit_date p_debit_source_hash p_credit_source_hash p_currency p_amount p_investment_portfolio'.split(' ');
const falseKeys='p_id p_investment_id p_bank_id p_portfolio_id p_investment_anchor p_bank_anchor p_investment_balance p_bank_balance p_investment_row p_bank_row p_investment_updated_at p_bank_updated_at p_original_date p_amount p_currency p_broker_hash p_bank_hash p_reason'.split(' ');
const isObj=(x:unknown):x is Obj=>!!x&&typeof x==='object'&&!Array.isArray(x);
function exactKeys(x:unknown,keys:string[]):Obj{
 if(!isObj(x)||Object.keys(x).length!==keys.length||!keys.every(k=>Object.prototype.hasOwnProperty.call(x,k)))throw Error('Supply all and only the required verified correction fields.');
 return x;
}
const text=(x:unknown)=>{if(typeof x!=='string'||!x.trim())throw Error('Required verified text is missing.');return x;};
const numeric=(x:unknown)=>{if(typeof x!=='number'||!Number.isFinite(x)||Math.abs(x)>1000000000)throw Error('A verified monetary amount is missing or invalid.');return x;};
const cents4=(x:number)=>Math.round(x*10000);
const hash=(x:unknown)=>/^[0-9a-f]{64}$/.test(text(x));
const uuid=(x:unknown)=>/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(text(x));
const date=(x:unknown)=>/^\d{4}-\d{2}-\d{2}$/.test(text(x))&&Number.isFinite(Date.parse(text(x)))&&new Date(text(x)).toISOString().slice(0,10)===x;
function parse(raw:string):Bundle{
 const top=exactKeys(JSON.parse(raw),['p_expected_before','p_expected_after','p_existing_debit','p_missing_transfer','p_false_transfer']);
 const e=exactKeys(top.p_existing_debit,[...commonKeys,'p_existing_debit_id','p_existing_updated_at']),m=exactKeys(top.p_missing_transfer,isObj(top.p_missing_transfer)&&'p_external_source_kind' in top.p_missing_transfer?[...commonKeys,'p_external_source_kind']:commonKeys),f=exactKeys(top.p_false_transfer,falseKeys);
 const before=numeric(top.p_expected_before),after=numeric(top.p_expected_after);
 const pos=(o:Obj)=>{const n=numeric(o.p_amount);if(n<=0||Math.abs(n*100-Math.round(n*100))>0.00001)throw Error('Principal must be positive to two decimals.');return n;};
 const external='p_external_source_kind' in m;
 if(external&&(!['external_personal_funds','external_gift','external_owner_confirmed'].includes(text(m.p_external_source_kind))||m.p_debit_account!==null||m.p_debit_anchor!==null||m.p_debit_balance!==null))throw Error('External source must be confirmed without a tracked debit account.');
 for(const x of [e,m]){
  for(const k of (x===m&&external?['p_id','p_credit_account','p_credit_anchor','p_investment_portfolio']:['p_id','p_debit_account','p_credit_account','p_debit_anchor','p_credit_anchor','p_investment_portfolio']))if(!uuid(x[k]))throw Error('Invalid account or audit reference.');
  if(!date(x.p_debit_date)||!date(x.p_credit_date)||!hash(x.p_debit_source_hash)||!hash(x.p_credit_source_hash)||x.p_debit_source_hash===x.p_credit_source_hash)throw Error('Invalid independent statement dates or references.');
  if(x!==m||!external)numeric(x.p_debit_balance);numeric(x.p_credit_balance);
 }
 for(const k of ['p_id','p_investment_id','p_bank_id','p_portfolio_id','p_investment_anchor','p_bank_anchor','p_investment_row','p_bank_row'])if(!uuid(f[k]))throw Error('Invalid false-transfer reference.');
 if(!uuid(e.p_existing_debit_id)||!text(e.p_existing_updated_at)||!text(f.p_investment_updated_at)||!text(f.p_bank_updated_at)||!date(f.p_original_date)||!hash(f.p_broker_hash)||!hash(f.p_bank_hash)||f.p_broker_hash===f.p_bank_hash||text(f.p_reason).trim().length<12)throw Error('Invalid original rows or independent false-transfer evidence.');
 numeric(f.p_investment_balance);numeric(f.p_bank_balance);
 if(e.p_credit_account!==m.p_credit_account||e.p_credit_account!==f.p_investment_id||e.p_investment_portfolio!==m.p_investment_portfolio||e.p_investment_portfolio!==f.p_portfolio_id||e.p_credit_anchor!==m.p_credit_anchor||e.p_credit_anchor!==f.p_investment_anchor||!['SAR','USD'].includes(text(e.p_currency))||e.p_currency!==m.p_currency||e.p_currency!==f.p_currency||new Set([e.p_id,m.p_id,f.p_id]).size!==3)throw Error('All corrections must target the same verified investment account, portfolio, and anchor.');
 if(cents4(after)-cents4(before)!==cents4(pos(e))+cents4(pos(m))+cents4(pos(f)))throw Error('The full economic capital difference does not reconcile.');
 return {p_bundle_id:crypto.randomUUID(),p_expected_before:before,p_expected_after:after,p_existing_debit:e,p_missing_transfer:m,p_false_transfer:f};
}

const HistoricalCapitalBundlePanel:React.FC=()=>{
 const ctx=useContext(DataContext),auth=useContext(AuthContext),confirm=useConfirmAction(),data=ctx?.data;
 const canUse=String(auth?.userRole??'').toLowerCase()==='admin';
 const anchors=useMemo(()=>matchedTransferAnchors(data?.accounts??[],data?.reconciliationAdjustments??[]),[data]);
 const [raw,setRaw]=useState(''),[verified,setVerified]=useState(false),[plan,setPlan]=useState<Bundle|null>(null),[status,setStatus]=useState(''),[busy,setBusy]=useState(false),[audits,setAudits]=useState<Audit[]>([]);
 const name=(id:unknown)=>anchors.find(a=>a.account.id===id)?.account.name??'Unknown account';
 const readAudit=async()=>{
  if(!canUse||!supabase)return;
  const {data:r,error}=await supabase.from('historical_capital_correction_bundles').select('id,before_capital,after_capital,currency,reversed_at').order('created_at',{ascending:false}).limit(200);
  if(error){setStatus(formatUnknownError(error));return;}setAudits((r??[]) as Audit[]);
 };
 const review=async()=>{
  if(!canUse||!supabase||!verified||busy)return;
  try{
   const next=parse(raw),e=next.p_existing_debit,m=next.p_missing_transfer,f=next.p_false_transfer;
   const anchor=(id:unknown,ref:unknown,cash:unknown)=>{
    if(!anchors.some(a=>a.account.id===id&&a.anchor.id===ref&&Number(a.account.balance)===cash))throw Error('A verified current account balance or anchor changed.');
   };
   anchor(e.p_debit_account,e.p_debit_anchor,e.p_debit_balance);anchor(e.p_credit_account,e.p_credit_anchor,e.p_credit_balance);
   if(!m.p_external_source_kind)anchor(m.p_debit_account,m.p_debit_anchor,m.p_debit_balance);anchor(m.p_credit_account,m.p_credit_anchor,m.p_credit_balance);
   anchor(f.p_investment_id,f.p_investment_anchor,f.p_investment_balance);anchor(f.p_bank_id,f.p_bank_anchor,f.p_bank_balance);
   const oldDebit=data?.transactions.find(t=>t.id===e.p_existing_debit_id&&t.accountId===e.p_debit_account&&t.category==='Savings & Investments'&&t.type==='expense'&&Number(t.amount)===-numeric(e.p_amount));
   const oldReceipt=data?.transactions.find(t=>t.id===f.p_bank_row&&t.accountId===f.p_bank_id&&t.category==='Transfer'&&t.transferRole==='principal_in'&&Number(t.amount)===numeric(f.p_amount));
   const oldWithdrawal=data?.investmentTransactions.find(t=>t.id===f.p_investment_row&&t.accountId===f.p_investment_id&&t.type==='withdrawal'&&Number(t.total)===numeric(f.p_amount)&&!t.note);
   if(!oldDebit||!oldReceipt||!oldWithdrawal)throw Error('The expected original ledger rows are missing or changed.');
   setBusy(true);
   const {data:capital,error}=await supabase.rpc('verified_bundle_capital',{p_account:e.p_credit_account,p_currency:e.p_currency});
   if(error)throw error;if(Number(capital)!==next.p_expected_before)throw Error('Live economic capital no longer matches the complete correction plan.');
   setPlan(next);setStatus('');
  }catch(e){setPlan(null);setStatus(formatUnknownError(e));}finally{setBusy(false);}
 };
 const apply=async()=>{
  if(!plan||!canUse||!supabase||busy)return;
  if(!await confirm({title:'Apply complete verified capital correction?',message:'All three linked corrections are executed together or rolled back together. No current account balance changes; each original corrected row remains auditable.',details:[String(plan.p_expected_before)+' → '+String(plan.p_expected_after)+' '+String(plan.p_existing_debit.p_currency),'Existing debit, missing transfer and false transfer'],confirmLabel:'Apply complete correction'}))return;
  setBusy(true);
  try{const {data:r,error}=await supabase.rpc('apply_historical_capital_bundle',plan);if(error)throw error;
   if(!r?.ok||Number(r.cash_delta)!==0||Number(r.after_capital)!==plan.p_expected_after)throw Error('Complete capital correction outcome not verified.');
   setStatus('Complete capital correction applied; all current account balances unchanged.');setRaw('');setVerified(false);setPlan(null);await ctx?.refreshData();await readAudit();
  }catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}
 };
 const reverse=async(id:string)=>{
  if(!canUse||!supabase||busy)return;
  if(!await confirm({title:'Reverse the complete capital correction?',message:'All three changes will reverse together; if unrelated capital changed, reversal will stop. Current cash remains unchanged.',variant:'danger',confirmLabel:'Reverse complete correction'}))return;
  setBusy(true);
  try{const {data:r,error}=await supabase.rpc('reverse_historical_capital_bundle',{p_bundle_id:id});if(error)throw error;if(!r?.ok||Number(r.cash_delta)!==0)throw Error('Bundle reversal not verified.');setStatus('Complete correction reversed; current cash unchanged.');await ctx?.refreshData();await readAudit();}catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}
 };
 if(!canUse)return null;
 return <details className="border rounded p-3" onToggle={e=>{if(e.currentTarget.open)void readAudit();}}>
 <summary className="font-medium text-sm">Complete verified historical capital correction</summary>
 <p className="text-xs text-slate-600 my-2">For three independently verified linked corrections only. Both full capital figures and every current account anchor must match exactly. All writes occur together or none. No private statement text or account numbers in the plan.</p>
 <label className="block text-xs">Verified complete correction plan (JSON)<textarea className="input-base w-full min-h-24" disabled={busy} value={raw} onChange={e=>{setRaw(e.target.value);setPlan(null);setVerified(false);setStatus('');}}/></label>
 <label className="block text-xs my-2"><input type="checkbox" checked={verified} disabled={busy} onChange={e=>{setVerified(e.target.checked);setPlan(null);}}/> I independently verified all three corrections and all current account balances, with a private backup.</label>
 <button type="button" className="btn-secondary" disabled={!verified||!raw||busy||!!plan} onClick={()=>void review()}>Review complete capital correction</button>
 {plan&&<div className="border rounded p-2 mt-2 text-sm">
 <p>Economic capital: {plan.p_expected_before} → {plan.p_expected_after} {String(plan.p_existing_debit.p_currency)}</p>
 <p>Existing debit: {name(plan.p_existing_debit.p_debit_account)} → {name(plan.p_existing_debit.p_credit_account)} · {String(plan.p_existing_debit.p_debit_date)} · {String(plan.p_existing_debit.p_amount)}</p>
 <p>Missing contribution: {plan.p_missing_transfer.p_external_source_kind?'Verified external source (no tracked debit)':name(plan.p_missing_transfer.p_debit_account)} → {name(plan.p_missing_transfer.p_credit_account)} · {String(plan.p_missing_transfer.p_debit_date)} · {String(plan.p_missing_transfer.p_amount)}</p>
 <p>Non-economic correction: {name(plan.p_false_transfer.p_investment_id)} / {name(plan.p_false_transfer.p_bank_id)} · {String(plan.p_false_transfer.p_original_date)} · {String(plan.p_false_transfer.p_amount)}</p>
 <p>All current account balances unchanged. One atomic operation.</p>
 <button type="button" className="btn-primary" disabled={busy} onClick={()=>void apply()}>Apply reviewed capital bundle</button>
 </div>}
 <div className="mt-4 text-xs"><button type="button" className="btn-secondary" disabled={busy} onClick={()=>void readAudit()}>Refresh capital bundle audit</button>{audits.map(a=><p key={a.id}>{a.before_capital} → {a.after_capital} {a.currency} · {a.reversed_at?'Reversed':'Applied'} {!a.reversed_at&&<button type="button" className="text-rose-700 ml-1" disabled={busy} onClick={()=>void reverse(a.id)}>Reverse complete bundle</button>}</p>)}</div>
 {status&&<p role="status" className="text-xs mt-2">{status}</p>}
 </details>;
};
export default HistoricalCapitalBundlePanel;

