import React,{useContext,useEffect,useState} from 'react';
import {AuthContext} from '../../context/AuthContext';
import {DataContext} from '../../context/DataContext';
import {supabase} from '../../services/supabaseClient';
import {useConfirmAction} from '../../hooks/useConfirmAction';
import {appCalendarTodayYmd} from '../../services/reconciliation/constants';
import {parseCardDatePlan,parseCardDateReversalPlan,cardDatePreview,type CardDatePlan,type CardDateReversalPlan,type CardDateAccount} from '../../services/reconciliation/verifiedCardPaymentDatePlan';
import {formatUnknownError} from '../../utils/formatUnknownError';
type Client=NonNullable<typeof supabase>;
type Reviewed={kind:'apply';plan:CardDatePlan}|{kind:'reverse';plan:CardDateReversalPlan};
const ensure=(ok:unknown,message:string)=>{if(!ok)throw Error(message);};
async function accountRead(db:Client,uid:string,accounts:CardDateAccount[],today:string){
 const types=new Map<string,string>();
 for(const a of accounts){
  const found=await db.from('accounts').select('id,type').eq('user_id',uid).eq('id',a.id).eq('currency','SAR').is('owner',null).eq('balance',a.balance).eq('updated_at',a.expected_updated_at).maybeSingle();
  ensure(!found.error&&found.data&&['Checking','Credit'].includes(String(found.data.type)),'Owned exact current SAR account mismatch.');
  types.set(a.id,String(found.data!.type));
  const anchor=await db.from('reconciliation_adjustments').select('id').eq('user_id',uid).eq('id',a.anchor_id).eq('entity_type','account').eq('entity_id',a.id).eq('mechanism','reconcile_balance').in('status',['applied','noop']).eq('effective_date',today).eq('actual_value',a.balance).is('reversed_by_adjustment_id',null).maybeSingle();
  ensure(!anchor.error&&anchor.data,'Same-day owner balance anchor missing for an account.');
 }
 return types;
}
async function checkPeriods(db:Client,uid:string,dates:string[]){
 const result=await db.from('period_locks').select('year_month').eq('user_id',uid).in('year_month',[...new Set(dates.map(x=>x.slice(0,7)))]);
 ensure(!result.error&&result.data&&result.data.length===0,'Historical or current period locked.');
}
async function readApply(db:Client,uid:string,p:CardDatePlan,today:string){
 const types=await accountRead(db,uid,p.p_accounts,today);
 await checkPeriods(db,uid,[today,...p.p_groups.flatMap(g=>[g.bank_posted_date,g.debit_old_date,g.credit_old_date])]);
 for(const g of p.p_groups){
  ensure(types.get(g.debit_account)==='Checking'&&types.get(g.credit_account)==='Credit','Only checking-to-card principal pairs allowed.');
  const group=await db.from('transactions').select('id').eq('user_id',uid).eq('transferGroupId',g.group_id);
  ensure(!group.error&&group.data&&group.data.length===2&&group.data.some(x=>x.id===g.debit_id)&&group.data.some(x=>x.id===g.credit_id),'Complete two-leg group mismatch.');
  for(const [id,account,role,type,amount,date,version] of [[g.debit_id,g.debit_account,'principal_out','expense',g.bank_amount,g.debit_old_date,g.debit_updated_at],[g.credit_id,g.credit_account,'principal_in','income',g.card_amount,g.credit_old_date,g.credit_updated_at]]){
   const leg=await db.from('transactions').select('id,note').eq('user_id',uid).eq('id',id).eq('accountId',account).eq('transferGroupId',g.group_id).eq('transferRole',role).eq('type',type).eq('amount',amount).eq('date',date).eq('updated_at',version).eq('status','Approved').in('category',['Transfer','Transfers']).is('historical_transfer_restoration_id',null).is('historical_false_transfer_reclassification_id',null).is('reconciliation_adjustment_id',null).maybeSingle();
   ensure(!leg.error&&leg.data&&!String(leg.data.note??'').startsWith('reconciliation:'),'Principal row changed or already carries audit linkage.');
  }
 }
}
async function readReverse(db:Client,uid:string,p:CardDateReversalPlan,today:string){
 await accountRead(db,uid,p.p_accounts,today);
 const groups=await db.from('verified_card_payment_date_groups').select('debit_id,credit_id,debit_account,credit_account,posted_date,before_debit,before_credit').eq('user_id',uid).eq('batch_id',p.p_batch);
 ensure(!groups.error&&groups.data&&groups.data.length>0,'Owned original correction batch unavailable.');
 const g=groups.data!;const ids=g.flatMap(x=>[String(x.debit_id),String(x.credit_id)]);
 ensure(ids.length===Object.keys(p.p_expected_versions).length&&ids.every(id=>p.p_expected_versions[id]),'Complete corrected row versions required.');
 const ac=[...new Set(g.flatMap(x=>[String(x.debit_account),String(x.credit_account)]))];
 ensure(ac.length===p.p_accounts.length&&p.p_accounts.every(a=>ac.includes(a.id)),'Complete original account scope required.');
 await checkPeriods(db,uid,[today,...g.flatMap(x=>[String(x.posted_date),String((x.before_debit as Record<string,unknown>)?.date),String((x.before_credit as Record<string,unknown>)?.date)])]);
 for(const id of ids){const row=await db.from('transactions').select('id').eq('user_id',uid).eq('id',id).eq('updated_at',p.p_expected_versions[id]).maybeSingle();ensure(!row.error&&row.data,'Corrected row version changed.');}
}
const VerifiedCardPaymentDatePanel:React.FC<{client?:Client|null}> = ({client=supabase})=>{
 const auth=useContext(AuthContext),ctx=useContext(DataContext),confirm=useConfirmAction();
 const uid=auth?.user?.id,admin=String(auth?.userRole??'').toLowerCase()==='admin'&&!!uid;
 const [input,setInput]=useState<Reviewed|null>(null),[checked,setChecked]=useState(false),[reviewed,setReviewed]=useState(false),[busy,setBusy]=useState(false),[status,setStatus]=useState('');
 useEffect(()=>{setInput(null);setChecked(false);setReviewed(false);setStatus('');},[uid,admin]);
 const load=async(f:File)=>{
  setReviewed(false);setChecked(false);setInput(null);setStatus('');
  if(f.size>500000){setStatus('Reviewed plan exceeds size limit.');return;}
  setBusy(true);try{const raw=await f.text(),shape=JSON.parse(raw);setInput(shape&&Object.prototype.hasOwnProperty.call(shape,'p_reversal')?{kind:'reverse',plan:parseCardDateReversalPlan(raw)}:{kind:'apply',plan:parseCardDatePlan(raw,appCalendarTodayYmd())});}catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}
 };
 const review=async()=>{
  if(!client||!uid||!admin||!input||!checked||busy)return;
  setBusy(true);setReviewed(false);setStatus('');
  try{if(input.kind==='apply')await readApply(client,uid,input.plan,appCalendarTodayYmd());else await readReverse(client,uid,input.plan,appCalendarTodayYmd());setReviewed(true);setStatus('Exact read-only preview passed. The server repeats all checks atomically.');}catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}
 };
 const apply=async()=>{
  if(!client||!uid||!admin||!input||!checked||!reviewed||busy)return;
  const current=input;setBusy(true);
  try{
   const details=current.kind==='apply'?cardDatePreview(current.plan).dates.map(x=>x.debitOld+' / '+x.creditOld+' → '+x.posted+' · '+x.amount+' SAR'):['Restore every original archived date; no amount or balance changes.'];
   if(!await confirm({title:current.kind==='apply'?'Apply reviewed linked-payment dates?':'Reverse whole linked-payment date correction?',message:'Only the two original principal dates and immutable audit metadata change. No new transactions, cash movement, category change or account balance change.',details,confirmLabel:current.kind==='apply'?'Apply verified payment dates':'Reverse all reviewed dates'}))return;
   const response=await client.rpc(current.kind==='apply'?'apply_verified_card_payment_dates':'reverse_verified_card_payment_dates',current.plan);
   if(response.error)throw response.error;
   const count=current.kind==='apply'?current.plan.p_groups.length:Object.keys(current.plan.p_expected_versions).length/2;
   if(response.data?.ok!==true||response.data?.groups!==count||Number(response.data?.cash_delta)!==0)throw Error('Outcome not verified. Retain the same private plan and verify before retrying.');
   setInput(null);setChecked(false);setReviewed(false);setStatus(current.kind==='apply'?'Verified payment dates corrected. Both account balances unchanged.':'Whole date correction reversed; original dates restored. Both balances unchanged.');
   try{await ctx?.refreshData();}catch{setStatus('Verified correction committed. Refresh to display the ledger.');}
  }catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}
 };
 if(!admin)return null;
 const preview=input?.kind==='apply'?cardDatePreview(input.plan):null;
 return <details className="border rounded p-3 mt-3"><summary className="text-sm font-medium">Correct verified linked card-payment dates</summary>
  <p className="text-xs my-2">Load the independently reviewed date-only plan or whole reversal plan. The file stays local until you approve the exact verified RPC scope. Never upload a bank statement here.</p>
  <label className="block text-xs">Load reviewed payment date JSON plan<input type="file" accept=".json,application/json" disabled={busy} onChange={e=>{const f=e.target.files?.[0];e.target.value='';if(f)void load(f);}}/></label>
  {input&&<div className="text-xs mt-2">{preview?<><p>{preview.groups} complete payment pairs · {preview.legs} date-only legs · {preview.totalPrincipalSar} SAR principal unchanged · cash delta 0.00 SAR</p><ul>{preview.dates.map(x=><li key={x.group}>{x.debitOld} / {x.creditOld} → {x.posted} · {x.amount} SAR</li>)}</ul></>:<p>Whole reversal of {Object.keys((input as {kind:'reverse';plan:CardDateReversalPlan}).plan.p_expected_versions).length} archived principal dates only.</p>}
   <label className="block my-2"><input type="checkbox" checked={checked} disabled={busy} onChange={e=>{setChecked(e.target.checked);setReviewed(false);}}/> I verified both source statements, original group identity, all current balances and private backup.</label>
   <button type="button" className="btn-secondary" disabled={!checked||reviewed||busy} onClick={()=>void review()}>Preview verified payment dates</button>
   {reviewed&&<button type="button" className="btn-primary ml-2" disabled={busy||!checked} onClick={()=>void apply()}>{input.kind==='apply'?'Apply reviewed payment dates':'Reverse reviewed payment dates'}</button>}
  </div>}
  {status&&<p className="text-xs mt-2" role="status">{status}</p>}</details>;
};
export default VerifiedCardPaymentDatePanel;
