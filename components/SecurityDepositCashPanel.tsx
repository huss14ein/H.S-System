import {useContext,useRef,useState} from 'react';
import {AuthContext} from '../context/AuthContext';
import {DataContext} from '../context/DataContext';
import {usePrivacyMask} from '../context/PrivacyContext';
import {supabase} from '../services/supabaseClient';

type Event={id:string;kind:string;source_date:string;amount_minor:string;transaction_id:string|null;voided:boolean};
type Case={id:string;kind:string;label:string;events:Event[]};
type Kind='outlay'|'return'|'cash_reversal';
const formatMinor=(v:string)=>/^\d+$/.test(v)?(BigInt(v)/100n).toString()+'.'+String(BigInt(v)%100n).padStart(2,'0'):'N/A';
const minor=(v:string)=>/^\d{1,12}\.\d{2}$/.test(v)?BigInt(v.replace('.','')):0n;
export default function SecurityDepositCashPanel({cases,onSaved}:{cases:Case[];onSaved:()=>Promise<void>}){
 const auth=useContext(AuthContext),ctx=useContext(DataContext),uid=auth?.user?.id,{maskSensitive,maskBalance}=usePrivacyMask();
 const [caseId,setCaseId]=useState(''),[account,setAccount]=useState(''),[kind,setKind]=useState<Kind>('outlay'),[amount,setAmount]=useState(''),[date,setDate]=useState(''),[reference,setReference]=useState(''),[receipt,setReceipt]=useState(''),[description,setDescription]=useState(''),[prior,setPrior]=useState(''),[confirmed,setConfirmed]=useState(false),[busy,setBusy]=useState(false),[status,setStatus]=useState('');
 const retry=useRef<{key:string;id:string}|null>(null);
 const resetConfirmation=()=>setConfirmed(false);
 const eligibleCases=cases.filter(c=>c.kind==='security_deposit');
 const selected=eligibleCases.find(c=>c.id===caseId);
 const accounts=(ctx?.data?.accounts??[]).filter(a=>a.user_id===uid&&a.currency==='SAR'&&['Checking','Savings','Cash'].includes(a.type)&&!a.owner);
 const bookedOutlay=selected?.events.some(e=>e.kind==='outlay'&&!e.voided);
 const canSave=!!selected&&accounts.some(a=>a.id===account)&&minor(amount)>0n&&!!date&&reference.trim().length>=3&&receipt.trim().length>=12&&description.trim().length>=3&&confirmed&&(kind==='outlay'?!bookedOutlay:!!bookedOutlay)&&(kind!=='cash_reversal'||!!prior);
 const save=async()=>{
  if(!canSave||busy||!supabase)return;
  const request={case_id:caseId,account_id:account,kind,amount,source_date:date,source_reference:reference.trim(),receipt_text:receipt,description:description.trim(),reverses_id:kind==='cash_reversal'?prior:null,confirmed:true};
  const key=JSON.stringify(request);
  if(retry.current?.key!==key)retry.current={key,id:crypto.randomUUID()};
  setBusy(true);setStatus('');
  try{
   const r=await supabase.rpc('record_my_security_deposit_cash',{p_id:retry.current.id,p_req:request});
   if(r.error||r.data?.financial_posting!==true||r.data?.classification_held!==true||r.data?.recognized_asset!==false||r.data?.budget_consumption!==false)throw Error();
   await onSaved();await ctx?.refreshData?.();
   setStatus('Recorded cash occurrence; source held, no budget expense, earned income or receivable asset.');retry.current=null;setConfirmed(false);setReceipt('');setReference('');setAmount('');setDescription('');
  }catch{setStatus('Posting not confirmed. Refresh case and account; check source duplication, date lock and exact amount before retry.');}
  finally{setBusy(false);}
 };
 if(!uid||String(auth?.userRole??'').toLowerCase()!=='admin')return null;
 return <section aria-label="Security deposit cash" className="border rounded-lg p-3 space-y-2 min-w-0">
  <h3 className="font-semibold">Security deposit cash · actual payment / return</h3>
  <p className="text-sm">Record an already completed cash movement from its original receipt. The balance changes once; no earned income, budget expense or verified receivable is created. Contract entitlement and any forfeiture require independent source review; never record a forfeiture as a second cash payment.</p>
  <div className="grid grid-cols-1 sm:grid-cols-2 gap-2">
   <label>Security deposit case<select className="input-base w-full" value={caseId} disabled={busy} onChange={e=>{setCaseId(e.target.value);setPrior('');resetConfirmation();}}><option value="">Select security deposit</option>{eligibleCases.map(c=><option key={c.id} value={c.id}>{maskSensitive?'••••':c.label}</option>)}</select></label>
   <label>Actual cash movement<select className="input-base w-full" value={kind} disabled={busy} onChange={e=>{setKind(e.target.value as Kind);setPrior('');resetConfirmation();}}><option value="outlay">Paid refundable deposit</option><option value="return">Received full / partial deposit return</option><option value="cash_reversal">Actual reversal of prior return</option></select></label>
   <label>Personal SAR cash account<select className="input-base w-full" value={account} disabled={busy} onChange={e=>{setAccount(e.target.value);resetConfirmation();}}><option value="">Select account</option>{accounts.map(a=><option value={a.id} key={a.id}>{maskSensitive?'••••':a.name} · {maskBalance(String(a.balance))}</option>)}</select></label>
   {kind==='cash_reversal'&&<label>Exact prior return<select className="input-base w-full" value={prior} disabled={busy} onChange={e=>{setPrior(e.target.value);resetConfirmation();}}><option value="">Select receipt</option>{selected?.events.filter(x=>x.kind==='return'&&!x.voided&&x.transaction_id).map(e=><option key={e.id} value={e.id}>{maskSensitive?'••••':e.source_date} · {maskBalance(formatMinor(e.amount_minor))} SAR</option>)}</select></label>}
   <label>Exact amount SAR<input className="input-base w-full" inputMode="decimal" placeholder="0.00" value={amount} disabled={busy} onChange={e=>{setAmount(e.target.value);resetConfirmation();}}/></label>
   <label>Actual receipt date<input className="input-base w-full" type="date" value={date} disabled={busy} onChange={e=>{setDate(e.target.value);resetConfirmation();}}/></label>
   <label>Receipt occurrence reference<input className="input-base w-full" maxLength={80} value={reference} disabled={busy} onChange={e=>{setReference(e.target.value);resetConfirmation();}}/></label>
   <label className="sm:col-span-2">Transaction description<input className="input-base w-full" maxLength={180} value={description} disabled={busy} onChange={e=>{setDescription(e.target.value);resetConfirmation();}}/></label>
   <label className="sm:col-span-2">Original receipt text (private account evidence)<textarea className="input-base w-full" maxLength={4000} value={receipt} disabled={busy} onChange={e=>{setReceipt(e.target.value);resetConfirmation();}}/></label>
   <label className="sm:col-span-2"><input type="checkbox" checked={confirmed} disabled={busy} onChange={e=>setConfirmed(e.target.checked)}/> I confirm this exact completed cash movement, not an already booked transaction or a payment instruction.</label>
   <button type="button" className="btn-primary" disabled={busy||!canSave} onClick={()=>void save()}>Record security deposit cash</button>
  </div>
  {bookedOutlay&&kind==='outlay'&&<p>Original outlay already evidenced. Use return, or link an existing transaction in source review.</p>}
  <p role="status">{status}</p>
 </section>;
}
