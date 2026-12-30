import { useState } from 'react';

export type GroupReceipt = {
  id: string; provider: string; currency: string; kind: string; amount_minor: string;
  financial_transaction_id: string; provider_reference: string; event_date: string;
  reversed: boolean; source_valid: boolean;
  members: {plan_id:string; amount_minor:string; source_occurrence:number; event_id:string}[];
};
type Plan = {plan_id:string;provider:string;currency:string;description:string;version:number;status:string;remaining_minor:string;refund_cases:Record<string,number>;schedule:{id:string;sequence:number;remaining_minor:string}[]};
type Posting = {id:string; date:string; description:string; amount:number; category?:string; status?:string; type?:string; transferGroupId?:string|null; recurringId?:string|null};
type Props = {plans:Plan[]; receipts:GroupReceipt[]|null; transactions:Posting[]; used:Set<string>; busy:boolean; save:(id:string,request:Record<string,unknown>)=>Promise<void>; mask:(value:string)=>string};
const labels = {payment:'Link one payment to multiple plans',refund_cash:'Link one cash refund to multiple plans',payment_reversal:'Reverse an entire grouped payment',cash_refund_reversal:'Reverse an entire grouped cash refund'} as const;
type Kind=keyof typeof labels;
export function groupMinor(value:string):bigint|null {
  if(!/^\d{1,10}(?:\.\d{1,2})?$/.test(value.trim()))return null;
  const [whole,frac='']=value.trim().split('.');const amount=BigInt(whole)*100n+BigInt(frac.padEnd(2,'0'));
  return amount>0n?amount:null;
}
function money(n:bigint){return `${n/100n}.${(n%100n).toString().padStart(2,'0')}`;}
function initial(){return {provider:'TAMARA',currency:'SAR',tx:'',ref:'',sha:'',prior:'',confirmed:false,amounts:{} as Record<string,string>,refunds:{} as Record<string,string>,cases:{} as Record<string,string>,occ:{} as Record<string,string>};}
export default function GroupedSettlementPanel({plans,receipts,transactions,used,busy,save,mask}:Props){
  const [kind,setKind]=useState<Kind>('payment'),[f,setF]=useState(initial),[requestId,setRequestId]=useState(()=>crypto.randomUUID()),[error,setError]=useState('');
  const reversal=kind.endsWith('reversal'), cashRefund=kind==='refund_cash', positive=kind==='refund_cash'||kind==='payment_reversal';
  const prior=receipts?.find(r=>r.id===f.prior&&!r.reversed&&r.source_valid&&r.kind===(kind==='payment_reversal'?'payment':'refund_cash'));
  const availablePlans=plans.filter(p=>p.status==='verified_lifecycle'&&(reversal?prior?.members.some(m=>m.plan_id===p.plan_id):p.provider===f.provider&&p.currency===f.currency)&&(reversal||cashRefund?true:BigInt(p.remaining_minor)>0n));
  const postings=transactions.filter(t=>t.status==='Approved'&&!used.has(t.id)&&!t.transferGroupId&&!t.recurringId&&Number.isFinite(t.amount)&&(positive?t.amount>0:t.amount<0)&&(positive?/refund|reimburse|استرداد|إرجاع|رد مبلغ|reversal|عكس/i.test(t.description+' '+(t.category??'')):kind==='payment'?/tamara|tabby|تمارا|تابي|installment|قسط|أقساط/i.test(t.description+' '+(t.category??'')):true));
  const posting=postings.find(t=>t.id===f.tx),postAmount=posting?groupMinor(String(Math.abs(posting.amount))):null;
  const members=availablePlans.flatMap(p=>{
    const alloc=p.schedule.filter(s=>f.amounts[s.id]?.trim()).map(s=>({id:s.id,minor:groupMinor(f.amounts[s.id]),remaining:BigInt(s.remaining_minor)}));
    const amount=reversal?BigInt(prior?.members.find(m=>m.plan_id===p.plan_id)?.amount_minor??'0'):cashRefund?(groupMinor(f.refunds[p.plan_id]??'')??0n):alloc.reduce((sum,a)=>sum+(a.minor??0n),0n);
    const entered=reversal||cashRefund?reversal||!!f.refunds[p.plan_id]?.trim():alloc.length>0;
    return entered?[{p,amount,alloc,caseRef:f.cases[p.plan_id]??'',occ:f.occ[p.plan_id]??''}]:[];
  });
  const total=members.reduce((sum,m)=>sum+m.amount,0n),occ=new Set(members.map(m=>m.occ));
  const valid=receipts!==null&&members.length>=2&&occ.size===members.length&&members.every(m=>m.amount>0n&&/^[1-9][0-9]{0,8}$/.test(m.occ)&&(reversal||cashRefund?reversal||!!m.caseRef&&m.amount<=BigInt(m.p.refund_cases[m.caseRef]??0):m.alloc.every(a=>a.minor!==null&&a.minor<=a.remaining)))&&(!reversal||prior&&prior.members.length===members.length)&&postAmount===total&&!!f.ref.trim()&&/^[0-9a-f]{64}$/.test(f.sha.trim().toLowerCase())&&f.confirmed;
  function patch<K extends keyof ReturnType<typeof initial>>(key:K,value:ReturnType<typeof initial>[K]){setF(old=>({...old,[key]:value,confirmed:key==='confirmed'?Boolean(value):false}));setError('');}
  function changeKind(value:Kind){setKind(value);setF(initial());setError('');setRequestId(crypto.randomUUID());}
  async function receipt(file:File|undefined){if(!file)return;if(file.size>20_000_000){setError('Receipt exceeds 20 MB.');return;}try{const b=await crypto.subtle.digest('SHA-256',await file.arrayBuffer());patch('sha',Array.from(new Uint8Array(b)).map(v=>v.toString(16).padStart(2,'0')).join(''));}catch(e){setError(String(e));}}
  async function submit(){
    if(!valid||!posting){setError('Confirmed receipt, exact posted amount, explicit member allocation and distinct source occurrences required.');return;}
    try{
      await save(requestId,{kind,provider:reversal?prior!.provider:f.provider,amount_minor:total.toString(),financial_transaction_id:posting.id,event_date:String(posting.date).slice(0,10),provider_reference:f.ref.trim(),source_sha:f.sha.trim().toLowerCase(),prior_group_id:reversal?prior!.id:null,confirmed:true,members:members.map(m=>({plan_id:m.p.plan_id,version:m.p.version,source_occurrence:Number(m.occ),...(reversal?{}:cashRefund?{refund_case_reference:m.caseRef,amount_minor:m.amount.toString()}:{allocations:m.alloc.map(a=>({id:a.id,minor:a.minor!.toString()}))})}))});
      setF(initial());setRequestId(crypto.randomUUID());setError('');
    }catch(e){setError(String((e as {message?:string})?.message??e));}
  }
  if(receipts===null)return <p role="status">Grouped settlement source unavailable; individual plans remain available.</p>;
  return <details className="rounded-xl border border-slate-200 p-3">
    <summary className="font-semibold cursor-pointer">Grouped provider settlement ({receipts.length})</summary>
    <p className="text-sm mt-2">Use one actual approved bank/card posting for two or more orders. The complete allocation must equal that posting. No additional cash, expense or refund income is created. If different budget categories apply, split the original posting in Transactions before linking it here; the linked posting is preserved for audit.</p>
    <form aria-label="Grouped provider settlement" className="grid gap-3 sm:grid-cols-2 mt-3" onSubmit={e=>{e.preventDefault();void submit();}}>
      <label>Grouped event<select className="w-full rounded border p-2" value={kind} onChange={e=>changeKind(e.target.value as Kind)}>{Object.entries(labels).map(([v,l])=><option key={v} value={v}>{l}</option>)}</select></label>
      {reversal?<label>Original grouped receipt<select className="w-full rounded border p-2" value={f.prior} onChange={e=>patch('prior',e.target.value)}><option value="">Select receipt</option>{receipts.filter(r=>!r.reversed&&r.source_valid&&r.kind===(kind==='payment_reversal'?'payment':'refund_cash')).map(r=><option key={r.id} value={r.id}>{r.provider} · {r.event_date} · {r.provider_reference} · {mask(money(BigInt(r.amount_minor))+' '+r.currency)}</option>)}</select></label>:<><label>Provider<select className="w-full rounded border p-2" value={f.provider} onChange={e=>{setF(old=>({...initial(),provider:e.target.value,currency:old.currency}));}}><option>TAMARA</option><option>TABBY</option><option>OTHER</option></select></label><label>Currency<select className="w-full rounded border p-2" value={f.currency} onChange={e=>setF(old=>({...initial(),currency:e.target.value,provider:old.provider}))}><option>SAR</option><option>USD</option></select></label></>}
      <label className="sm:col-span-2">Existing approved posting<select className="w-full rounded border p-2" value={f.tx} onChange={e=>patch('tx',e.target.value)}><option value="">Select one recorded posting</option>{postings.map(t=><option key={t.id} value={t.id}>{t.date} · {t.description} · {mask(String(t.amount))}</option>)}</select></label>
      <label>Provider receipt reference<input className="w-full rounded border p-2" value={f.ref} onChange={e=>patch('ref',e.target.value)} required/></label>
      <label>Original provider receipt (optional file for hash)<input className="w-full" type="file" onChange={e=>void receipt(e.target.files?.[0])}/></label>
      <label className="sm:col-span-2">Receipt SHA-256<input className="w-full rounded border p-2" value={f.sha} onChange={e=>patch('sha',e.target.value)} required minLength={64} maxLength={64}/></label>
      <fieldset className="sm:col-span-2 grid gap-2"><legend className="font-semibold">Exact plan allocations</legend>{availablePlans.length<2&&<p>Two verified eligible plans are required.</p>}{availablePlans.map(p=><section key={p.plan_id} className="rounded border p-3 space-y-2"><h3 className="font-medium">{p.description}</h3>{reversal?<p>Restore original group member: {mask(money(BigInt(prior!.members.find(m=>m.plan_id===p.plan_id)!.amount_minor))+' '+p.currency)}</p>:cashRefund?<><label>Pending refund case<select className="w-full rounded border p-2" value={f.cases[p.plan_id]??''} onChange={e=>patch('cases',{...f.cases,[p.plan_id]:e.target.value})}><option value="">Select confirmed case</option>{Object.entries(p.refund_cases??{}).filter(([,n])=>n>0).map(([k,n])=><option key={k} value={k}>{k} · {mask(money(BigInt(n)))}</option>)}</select></label><label>Member refund amount<input className="w-full rounded border p-2" inputMode="decimal" value={f.refunds[p.plan_id]??''} onChange={e=>patch('refunds',{...f.refunds,[p.plan_id]:e.target.value})}/></label></>:p.schedule.filter(s=>BigInt(s.remaining_minor)>0n).map(s=><label className="block" key={s.id}>#{s.sequence} · {mask(money(BigInt(s.remaining_minor))+' '+p.currency)} remaining<input aria-label={p.description+' installment '+s.sequence+' allocation'} className="w-full rounded border p-2" inputMode="decimal" value={f.amounts[s.id]??''} onChange={e=>patch('amounts',{...f.amounts,[s.id]:e.target.value})}/></label>)}
      <label>Source receipt occurrence<input aria-label={p.description+' source receipt occurrence'} type="number" min="1" className="w-full rounded border p-2" value={f.occ[p.plan_id]??''} onChange={e=>patch('occ',{...f.occ,[p.plan_id]:e.target.value})}/></label></section>)}</fieldset>
      <div className="sm:col-span-2 rounded bg-slate-50 p-3"><p>Allocated: {mask(money(total))} · Posting: {postAmount===null?'Not selected':mask(money(postAmount))}</p><p className="text-sm">{postAmount===total&&total>0n?'Exact amount match':'Allocation must match the posting exactly.'}</p></div>
      <label className="sm:col-span-2 flex gap-2"><input type="checkbox" checked={f.confirmed} onChange={e=>patch('confirmed',e.target.checked)}/> I verified the single posted transaction and each provider receipt allocation.</label>
      <button className="rounded bg-sky-700 px-3 py-2 text-white" disabled={!valid||busy}>Save grouped settlement</button>
    </form>{error&&<p role="alert" className="text-red-700">{error}</p>}
    <div className="mt-3 space-y-2">{receipts.map(r=><article key={r.id} className="rounded border p-3 text-sm"><p className="font-medium">{r.provider} · {r.kind.replace(/_/g,' ')} · {r.event_date}</p><p>{mask(money(BigInt(r.amount_minor))+' '+r.currency)} · {r.members.length} plans · one posted receipt</p><p>{r.source_valid?(r.reversed?'Reversed':'Source verified'):'Source changed; review required'}</p></article>)}</div>
  </details>;
}
