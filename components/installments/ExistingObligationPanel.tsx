import {usePrivacyMask} from '../../context/PrivacyContext';
import { useEffect, useState } from 'react';
import { supabase } from '../../services/supabaseClient';

type Row = {id:string;provider:string;merchant:string;provider_sequence:number;observed_minor:string;remaining_minor:string;snapshot_date:string;due_date:string;due_in_days:number|null;source_sha256:string;source_ordinal:number};
const money=(minor:string)=>{const n=BigInt(minor);return `${n/100n}.${String(n%100n).padStart(2,'0')} SAR`;};
export default function ExistingObligationPanel({refresh,refreshKey=0,onChanged}:{refresh:()=>Promise<void>;refreshKey?:number;onChanged?:()=>void}) {
 const {maskSensitive,maskBalance}=usePrivacyMask();
 const [loaded,setLoaded]=useState(false);
 const [rows,setRows]=useState<Row[]>([]);
 const [error,setError]=useState('');
 const [busy,setBusy]=useState(false);
 const [form,setForm]=useState({provider:'TAMARA',merchant:'',sequence:'',amount:'',snapshot:'',due:'',relative:'',sha:'',ordinal:'',confirmed:false});
 const load=async()=>{setLoaded(false);if(!supabase)return;const {data,error:e}=await supabase.rpc('read_imported_installment_obligations');if(e)throw e;setRows((data??[]) as Row[]);setLoaded(true);};
 useEffect(()=>{void load().catch(e=>setError(e.message));},[refreshKey]);
 const fields=[['merchant','Merchant','text'],['sequence','Provider installment number','number'],['amount','Outstanding SAR','text'],['snapshot','Source snapshot date','date'],['due','Due date','date'],['relative','Days from snapshot (optional)','number'],['sha','Source SHA-256','text'],['ordinal','Source occurrence number','number']] as const;
 async function submit(){
  setError('');setBusy(true);
  try{
   if(!supabase||!form.confirmed)throw new Error('Confirm the source observation first.');
   if(!/^[0-9]+(?:\.[0-9]{1,2})?$/.test(form.amount))throw new Error('Enter exact SAR with at most two decimals.');
   const [whole,frac='']=form.amount.split('.');const minor=BigInt(whole)*100n+BigInt(frac.padEnd(2,'0'));
   const {error:e}=await supabase.rpc('import_existing_installment',{p_provider:form.provider,p_merchant:form.merchant,p_sequence:Number(form.sequence),p_minor:minor.toString(),p_snapshot:form.snapshot,p_due:form.due,p_relative_days:form.relative===''?null:Number(form.relative),p_sha:form.sha,p_ordinal:Number(form.ordinal)});
   if(e)throw e;await load();await refresh();onChanged?.();setForm(f=>({...f,merchant:'',amount:'',sequence:'',ordinal:'',confirmed:false}));
  }catch(e){setError(e instanceof Error?e.message:String((e as {message?:string})?.message??e));}finally{setBusy(false);}
 }
 const total=loaded?rows.reduce((sum,r)=>sum+BigInt(r.remaining_minor),0n):null;
 return <section className="rounded-xl border border-slate-200 bg-white p-4 space-y-3" aria-label="Existing provider obligations">
  <h2 className="font-semibold text-slate-900">Existing Tamara / Tabby obligations</h2>
  <p className="text-sm text-slate-600">Record outstanding installments from an existing provider snapshot, not a new purchase. Original purchase price, previous repayments and order identity stay unknown unless independently verified. For current remaining amounts or newer evidence use the source-linked lifecycle and payment calendar; never add this snapshot again. No cash or expense is created.</p>
  <p className="font-semibold">Imported snapshot reference total (not current outstanding): {total===null?'N/A — source read unavailable':maskBalance(money(total.toString()))}</p>
  {loaded&&!maskSensitive&&rows.map(r=><div key={r.id} className="rounded border p-3 text-sm"><strong>{r.provider} · {r.merchant}</strong><p>Provider installment {r.provider_sequence} · {money(r.remaining_minor)} at imported snapshot</p><p>Source {r.snapshot_date} · due {r.due_date}{r.due_in_days===null?'':` (derived from ${r.due_in_days} days)`}</p><p className="break-all text-xs">Source {r.source_sha256} · occurrence {r.source_ordinal}</p></div>)}
  {!maskSensitive&&<form className="grid grid-cols-1 gap-3 sm:grid-cols-2" onSubmit={e=>{e.preventDefault();void submit();}}>
   <label className="text-sm">Provider<select className="w-full rounded border p-2" value={form.provider} onChange={e=>setForm({...form,provider:e.target.value})}><option>TAMARA</option><option>TABBY</option></select></label>
   {fields.map(([key,label,type])=><label className="text-sm" key={key}>{label}<input className="w-full rounded border p-2" type={type} required={key!=='relative'} value={form[key]} onChange={e=>setForm({...form,[key]:e.target.value})}/></label>)}
   <label className="sm:col-span-2 flex gap-2 text-sm"><input type="checkbox" checked={form.confirmed} onChange={e=>setForm({...form,confirmed:e.target.checked})}/> I verified the outstanding amount and source occurrence, not the full original plan.</label>
   <button disabled={busy||!form.confirmed} className="rounded bg-sky-700 px-4 py-2 text-white disabled:opacity-40" type="submit">Import existing obligation</button>
  </form>}{error&&<p role="alert" className="text-sm text-red-700">{error}</p>}
 </section>;
}
