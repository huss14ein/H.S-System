import {useContext,useState} from 'react';
import {AuthContext} from '../../context/AuthContext';
import {supabase} from '../../services/supabaseClient';
import {useConfirmAction} from '../../hooks/useConfirmAction';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {parseNativeSarPlan,type NativeSarPlan} from '../../services/exactNativeSarEvidencePlan';
import {formatUnknownError} from '../../utils/formatUnknownError';
type Result={id:string;symbol:string;row_count:number;gross_fifo_sar:string;source_cash_sar:string;unclassified_sar:string};
type Audit={id:string;symbol:string;revoked:boolean};
export default function ExactNativeSarCommitPanel(){
 const auth=useContext(AuthContext),confirm=useConfirmAction(),{maskBalance}=usePrivacyMask();
 const admin=String(auth?.userRole??'').toLowerCase()==='admin'&&!!auth?.user?.id;
 const [plan,setPlan]=useState<NativeSarPlan|null>(null),[result,setResult]=useState<Result|null>(null),[checked,setChecked]=useState(false),[busy,setBusy]=useState(false),[status,setStatus]=useState(''),[audits,setAudits]=useState<Audit[]>([]),[reason,setReason]=useState('');
 const clear=()=>{setPlan(null);setResult(null);setChecked(false);};
 const refresh=async()=>{if(!admin||!supabase)return;const {data,error}=await supabase.rpc('list_exact_native_sar_source_evidence');if(error||!Array.isArray(data))throw Error('Native source list unavailable.');setAudits(data);};
 const load=async(f:File)=>{clear();setStatus('');setBusy(true);try{if(f.size>2000000)throw Error('Plan too large.');setPlan(parseNativeSarPlan(await f.text()));}catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}};
 const valid=(d:any)=>!!plan&&d?.ok===true&&d.currency==='SAR'&&d.source_evidence_only===true&&d.ledger_mutated===false&&d.financial_fingerprint_unchanged===true&&d.id===plan.id&&d.symbol===plan.symbol&&d.row_count===plan.events.length&&typeof d.gross_fifo_sar==='string'&&typeof d.source_cash_sar==='string'&&typeof d.unclassified_sar==='string';
 const preview=async()=>{if(!admin||!supabase||busy||!checked||!plan)return;setBusy(true);setResult(null);setStatus('');try{
  const {data,error}=await supabase.rpc('preview_exact_native_sar_source_evidence',{p:plan});if(error)throw error;if(!valid(data))throw Error('Native SAR preview not verified.');setResult(data);setStatus('Native SAR source reviewed; no financial rows changed.');
 }catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}};
 const apply=async()=>{if(!admin||!supabase||busy||!checked||!plan||!result)return;setBusy(true);try{
  if(!await confirm({title:'Commit native SAR source evidence?',message:'Original Saudi execution prices and settlement stay in SAR. Legacy USD rows, all cash and holdings remain unchanged. No exchange rate or fee is inferred.',details:[result.symbol+': '+result.row_count+' executions, native SAR only'],confirmLabel:'Commit native SAR source evidence'}))return;
  const {data,error}=await supabase.rpc('commit_exact_native_sar_source_evidence',{p:plan});if(error)throw error;if(!valid(data))throw Error('Native commit not verified. Retain reviewed plan.');clear();setStatus('Native SAR source evidence committed; financial fingerprint unchanged.');await refresh();
 }catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}};
 const revoke=async(a:Audit)=>{if(!admin||!supabase||busy||reason.trim().length<8||reason.trim().length>500)return;setBusy(true);try{
  if(!await confirm({title:'Revoke native source claim?',message:'Evidence remains immutable for audit. No trade or balance changes.',variant:'danger',confirmLabel:'Revoke native SAR source evidence'}))return;
  const {data,error}=await supabase.rpc('revoke_exact_native_sar_source_evidence',{p_commit:a.id,p_reason:reason.trim()});if(error)throw error;if(data!==true)throw Error('Revocation not verified.');setStatus('Native SAR source claim revoked; original evidence retained.');setReason('');await refresh();
 }catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}};
 if(!admin)return null;
 return <details className="border rounded p-3 mt-2" onToggle={e=>{if(e.currentTarget.open)void refresh().catch(x=>setStatus(formatUnknownError(x)));}}><summary className="text-sm font-medium">Commit native SAR execution evidence</summary>
  <p className="text-xs">Reviewed exact source JSON only, not statements. Native Saudi prices and SAR settlement are separate from legacy USD fields and USD gross scope.</p>
  <label className="text-xs block">Reviewed native SAR JSON plan<input type="file" accept=".json,application/json" disabled={busy} onChange={e=>{const f=e.target.files?.[0];e.target.value='';if(f)void load(f);}}/></label>
  {plan&&<div className="text-xs"><p>{plan.symbol} · {plan.events.length} executions · native SAR · cash remains {maskBalance(plan.expected_cash+' SAR')}</p><label className="block"><input type="checkbox" checked={checked} disabled={busy} onChange={e=>{setChecked(e.target.checked);setResult(null);}}/> I verified official Saudi identity, source facts, current ledger and private backup.</label>
  <button type="button" className="btn-secondary" disabled={!checked||busy||!!result} onClick={()=>void preview()}>Preview native SAR evidence</button>
  {result&&<><p>Exact source gross FIFO: {maskBalance(result.gross_fifo_sar+' SAR')} · settled signed cash {maskBalance(result.source_cash_sar+' SAR')} · unclassified difference {maskBalance(result.unclassified_sar+' SAR')}</p><button type="button" className="btn-primary" disabled={busy||!checked} onClick={()=>void apply()}>Commit reviewed native evidence</button></>}
  </div>}
  {audits.length>0&&<><label className="block text-xs">Reason for native revocation<input className="input-base w-full" value={reason} onChange={e=>setReason(e.target.value)} maxLength={500} disabled={busy}/></label>{audits.map(a=><p className="text-xs" key={a.id}>{a.symbol}: {a.revoked?'Revoked':'Native source evidence recorded'} {!a.revoked&&<button type="button" disabled={busy||reason.trim().length<8} onClick={()=>void revoke(a)}>Revoke {a.symbol} native source claim</button>}</p>)}</>}
  {status&&<p role="status" className="text-xs">{status}</p>}
 </details>;
}
