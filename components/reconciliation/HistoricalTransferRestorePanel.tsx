import React,{useContext,useMemo,useState} from 'react';
import {DataContext} from '../../context/DataContext';
import {AuthContext} from '../../context/AuthContext';
import {supabase} from '../../services/supabaseClient';
import {useConfirmAction} from '../../hooks/useConfirmAction';
import {formatUnknownError} from '../../utils/formatUnknownError';
import {isPersonalWealth} from '../../utils/wealthScope';
import {matchedTransferAnchors,validateHistoricalTransferSelection} from '../../services/reconciliation/historicalTransferRestoration';

type Audit={id:string;debit_account_id:string;credit_account_id:string;debit_date:string;credit_date:string;amount:number;currency:string;reversed_at:string|null};
type Plan=ReturnType<typeof validateHistoricalTransferSelection>&{p_id:string;p_existing_debit_id?:string;p_existing_updated_at?:string};
const HistoricalTransferRestorePanel:React.FC=()=>{
 const ctx=useContext(DataContext),auth=useContext(AuthContext),confirm=useConfirmAction();
 const canRestore=String(auth?.userRole??'').toLowerCase()==='admin';
 const data=ctx?.data;
 const anchors=useMemo(()=>matchedTransferAnchors(data?.accounts??[],data?.reconciliationAdjustments??[]),[data]);
 const [f,setF]=useState({debitId:'',creditId:'',debitDate:'',creditDate:'',debitHash:'',creditHash:'',amount:'',portfolioId:'',verified:false,existingDebitId:''});
 const [prepared,setPrepared]=useState<Plan|null>(null);
 const [status,setStatus]=useState(''),[busy,setBusy]=useState(false),[audits,setAudits]=useState<Audit[]>([]);
 const d=anchors.find(a=>a.account.id===f.debitId),c=anchors.find(a=>a.account.id===f.creditId);
 const invAccount=d?.account.type==='Investment'?d.account.id:c?.account.type==='Investment'?c.account.id:null;
 const portfolios=(data?.investments??[]).filter(p=>p.accountId===invAccount&&isPersonalWealth(p));
 const repairRoute=d?.account.type&&['Checking','Savings'].includes(d.account.type)&&c?.account.type==='Investment';
 const existingCandidates=repairRoute?(data?.transactions??[]).filter(t=>t.accountId===f.debitId&&t.type==='expense'
   &&t.status==='Approved'&&t.category==='Savings & Investments'&&!t.transferGroupId&&!t.historicalTransferRestorationId
   &&!t.recurringId&&!t.statementId&&!t.note&&!t.categoryId&&Number(t.amount)===-Number(f.amount)
   &&Math.abs(Date.parse(t.date.slice(0,10))-Date.parse(f.debitDate))<=7*86400000):[];
 const names=new Map((data?.accounts??[]).map(a=>[a.id,a.name]));
 const edit=(p:Partial<typeof f>)=>{setF(x=>({...x,...p}));setPrepared(null);setStatus('');};
 const readAudit=async()=>{
   if(!canRestore||!supabase)return;
   const {data:rows,error}=await supabase.from('historical_transfer_restorations').select('id,debit_account_id,credit_account_id,debit_date,credit_date,amount,currency,reversed_at').order('created_at',{ascending:false}).limit(300);
   if(error){setStatus(formatUnknownError(error));return;}setAudits((rows??[]) as Audit[]);
 };
 const review=async()=>{
   try{
     const p=validateHistoricalTransferSelection({debit:d,credit:c,debitDate:f.debitDate,creditDate:f.creditDate,debitHash:f.debitHash,creditHash:f.creditHash,
        amount:f.amount,portfolio:portfolios.find(p=>p.id===f.portfolioId),bothSourcesVerified:f.verified});
     if(f.existingDebitId){
       const selected=existingCandidates.find(t=>t.id===f.existingDebitId);
       if(!selected||!supabase||!repairRoute)throw Error('Select the independently verified existing bank debit.');
       setBusy(true);
       const {data:row,error}=await supabase.from('transactions').select('id,date,description,amount,category,status,updated_at').eq('id',selected.id).maybeSingle();
       if(error)throw error;
       if(!row||!row.updated_at||row.date!==selected.date.slice(0,10)||row.description!==selected.description
         ||Number(row.amount)!==Number(selected.amount)||row.category!==selected.category||row.status!==selected.status)
         throw Error('The existing transaction changed; refresh and review it again.');
       setPrepared({...p,p_id:crypto.randomUUID(),p_existing_debit_id:row.id,p_existing_updated_at:row.updated_at});
     }else setPrepared({...p,p_id:crypto.randomUUID()});
     setStatus('');
   }catch(e){setPrepared(null);setStatus(formatUnknownError(e));}finally{setBusy(false);}
 };
 const apply=async()=>{
   if(!canRestore||!prepared||!supabase||busy)return;
   const plan=prepared;
   const ok=await confirm({title:'Restore the independently verified historical transfer?',message:plan.p_existing_debit_id?'The existing bank expense will be reclassified in place and only the missing investment principal restored. Neither current balance changes.':'Both statement dates will be preserved. The paired basis corrections are not cash movements. Neither current balance changes.',
     details:[`${plan.p_amount} ${plan.p_currency}`,`${names.get(plan.p_debit_account)} · ${plan.p_debit_date}`,`${names.get(plan.p_credit_account)} · ${plan.p_credit_date}`],confirmLabel:plan.p_existing_debit_id?'Repair existing debit':'Restore both legs'});
   if(!ok)return;setBusy(true);
   try{
     const {data:result,error}=await supabase.rpc(plan.p_existing_debit_id?'repair_historical_investment_debit':'restore_historical_transfer',plan);
     if(error)throw error;if(!result?.ok ||Number(result.cash_delta)!==0)throw Error('Historical transfer outcome not verified. Keep the same pair for retry.');
     setStatus(result.already_applied?'Already restored; no duplicate legs.':plan.p_existing_debit_id?'Existing debit repaired without a second charge; both current balances unchanged.':'Both historical principal legs restored; both current balances unchanged.');
     setPrepared(null);setF(x=>({...x,debitHash:'',creditHash:'',amount:'',verified:false,existingDebitId:''}));
     await ctx?.refreshData();await readAudit();
   }catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}
 };
 const reverse=async(id:string)=>{
   if(!canRestore||!supabase||busy)return;
   const ok=await confirm({title:'Reverse the entire historical transfer?',message:'All affected ledger legs are reversed as one correction; if an existing debit was repaired, its original record is restored. Audit remains and balances do not change.',variant:'danger',confirmLabel:'Reverse historical transfer'});
   if(!ok)return;setBusy(true);
   try{
     const{data:result,error}=await supabase.rpc('reverse_historical_transfer',{p_id:id});
     if(error)throw error;if(!result?.ok||Number(result.cash_delta)!==0)throw Error('Transfer reversal was not verified.');
     setStatus('Historical transfer reversed; both balances unchanged.');await ctx?.refreshData();await readAudit();
   }catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}
 };
 if(!canRestore)return null;
 return <details className="border rounded p-3" onToggle={e=>{if(e.currentTarget.open)void readAudit();}}>
  <summary className="font-medium text-sm">Restore verified historical transfer</summary>
  <p className="text-xs text-slate-600 my-2">Operator workflow for principal transfers only. First corroborate both independent statements, their original posting dates and the account cash bridge. Both current account balances must already match an independently verified same-day anchor. No fees, currency conversion or unsupported routes. Never paste personal details or statement contents.</p>
  <div className="grid grid-cols-1 md:grid-cols-2 gap-2">
    <label className="block text-xs">Debit account<select className="input-base w-full" disabled={busy} value={f.debitId} onChange={e=>edit({debitId:e.target.value,portfolioId:'',existingDebitId:'',verified:false})}>
      <option value="">Choose matched debit account</option>{anchors.map(a=><option key={a.account.id} value={a.account.id}>{a.account.name} · {a.account.balance}</option>)}</select></label>
    <label className="block text-xs">Credit account<select className="input-base w-full" disabled={busy} value={f.creditId} onChange={e=>edit({creditId:e.target.value,portfolioId:'',existingDebitId:'',verified:false})}>
      <option value="">Choose matched credit account</option>{anchors.map(a=><option key={a.account.id} value={a.account.id}>{a.account.name} · {a.account.balance}</option>)}</select></label>
    <label className="block text-xs">Debit posting date<input type="date" className="input-base w-full" disabled={busy} value={f.debitDate} onChange={e=>edit({debitDate:e.target.value,existingDebitId:'',verified:false})}/></label>
    <label className="block text-xs">Credit posting date<input type="date" className="input-base w-full" disabled={busy} value={f.creditDate} onChange={e=>edit({creditDate:e.target.value})}/></label>
    <label className="block text-xs">Debit statement source hash<input className="input-base w-full" disabled={busy} value={f.debitHash} onChange={e=>edit({debitHash:e.target.value})} placeholder="SHA-256"/></label>
    <label className="block text-xs">Credit statement source hash<input className="input-base w-full" disabled={busy} value={f.creditHash} onChange={e=>edit({creditHash:e.target.value})} placeholder="SHA-256"/></label>
    <label className="block text-xs">Verified equal principal ({d?.account.currency??'SAR'})<input type="number" min="0.01" step="0.01" className="input-base w-full" disabled={busy} value={f.amount} onChange={e=>edit({amount:e.target.value,existingDebitId:'',verified:false})}/></label>
    {invAccount&&<label className="block text-xs">Investment portfolio<select className="input-base w-full" disabled={busy} value={f.portfolioId} onChange={e=>edit({portfolioId:e.target.value})}><option value="">Choose verified portfolio</option>{portfolios.map(p=><option key={p.id} value={p.id}>{p.name}</option>)}</select></label>}
  </div>
  {repairRoute&&<label className="block text-xs mt-2">Verified existing bank debit (only if already recorded as an investment expense)
    <select className="input-base w-full" disabled={busy} value={f.existingDebitId} onChange={e=>edit({existingDebitId:e.target.value,verified:false})}>
      <option value="">No existing debit — both principal legs are missing</option>
      {existingCandidates.map(t=><option key={t.id} value={t.id}>{t.date} · {t.description} · {t.amount}</option>)}
    </select></label>}
  <label className="block text-xs my-2"><input type="checkbox" disabled={busy} checked={f.verified} onChange={e=>edit({verified:e.target.checked})}/> {f.existingDebitId?'I verified both statements, the existing debit, the missing credit and the current cash bridge.':'I verified both statement sources and the current cash bridge, and confirmed the principal is missing on both sides.'}</label>
  <button type="button" className="btn-secondary" disabled={busy||!!prepared||!f.verified} onClick={()=>void review()}>Review historical transfer</button>
  {prepared&&<div className="border rounded p-2 mt-2 text-sm">
   <p>{names.get(prepared.p_debit_account)}: {prepared.p_debit_date} &minus;{prepared.p_amount} {prepared.p_currency}</p>
   <p>{names.get(prepared.p_credit_account)}: {prepared.p_credit_date} +{prepared.p_amount} {prepared.p_currency}</p>
   {prepared.p_existing_debit_id&&<p>Existing bank debit will be reclassified, not posted a second time.</p>}<p>Both current balances: unchanged.</p>
   <button type="button" className="btn-primary mt-2" disabled={busy} onClick={()=>void apply()}>Restore verified transfer</button>
  </div>}
  <div className="mt-4 text-xs">
   <button type="button" className="btn-secondary" disabled={busy} onClick={()=>void readAudit()}>Refresh historical transfer audit</button>
   {audits.map(a=><p key={a.id} className="mt-2">{names.get(a.debit_account_id)??'Debit'} → {names.get(a.credit_account_id)??'Credit'} · {a.debit_date} / {a.credit_date} · {a.amount} {a.currency} · {a.reversed_at?'Reversed':'Applied'} {!a.reversed_at&&<button type="button" className="text-rose-700 ml-1" disabled={busy} onClick={()=>void reverse(a.id)}>Reverse all legs</button>}</p>)}
  </div>
  {status&&<p className="text-xs mt-2" role="status">{status}</p>}
 </details>;
};
export default HistoricalTransferRestorePanel;
