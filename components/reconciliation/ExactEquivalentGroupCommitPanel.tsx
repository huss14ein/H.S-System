import {useContext,useState} from 'react';
import {AuthContext} from '../../context/AuthContext';
import {supabase} from '../../services/supabaseClient';
import {useConfirmAction} from '../../hooks/useConfirmAction';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {parseEquivalentGroupPlan,type EquivalentGroupPlan} from '../../services/exactEquivalentGroupPlan';
import {formatUnknownError} from '../../utils/formatUnknownError';
type Result={id:string;symbol:string;row_count:number;ledger_field_difference_count:number;fifo_realized_exact_usd:string;unclassified_difference_sar:string};
type Audit={id:string;symbol:string;created_at:string;revoked:boolean};
export default function ExactEquivalentGroupCommitPanel(){
 const auth=useContext(AuthContext),confirm=useConfirmAction(),{maskBalance}=usePrivacyMask();
 const admin=String(auth?.userRole??'').toLowerCase()==='admin'&&!!auth?.user?.id;
 const [plans,setPlans]=useState<EquivalentGroupPlan[]>([]),[result,setResult]=useState<Result[]>([]),[checked,setChecked]=useState(false),[busy,setBusy]=useState(false),[status,setStatus]=useState(''),[audits,setAudits]=useState<Audit[]>([]),[reason,setReason]=useState('');
 const clear=()=>{setPlans([]);setResult([]);setChecked(false);};
 const refresh=async()=>{if(!admin||!supabase)return;const {data,error}=await supabase.rpc('list_exact_equivalent_group_evidence');if(error||!Array.isArray(data))throw Error('Group evidence list unavailable.');setAudits(data);};
 const load=async(file:File)=>{clear();setStatus('');setBusy(true);try{if(file.size>2000000)throw Error('Plan too large.');setPlans(parseEquivalentGroupPlan(await file.text()));}catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}};
 const validate=(d:any)=>d?.ok===true&&d.rows===plans.length&&d.source_evidence_only===true&&d.ledger_mutated===false&&d.financial_fingerprint_unchanged===true&&Array.isArray(d.results)&&d.results.length===plans.length&&plans.every(p=>d.results.some((r:Result)=>r.id===p.id&&r.symbol===p.symbol&&r.row_count===p.events.length&&Number.isSafeInteger(r.ledger_field_difference_count)&&r.ledger_field_difference_count>=0&&typeof r.fifo_realized_exact_usd==='string'&&typeof r.unclassified_difference_sar==='string'));
 const preview=async()=>{if(!admin||!supabase||busy||!checked||!plans.length)return;setBusy(true);setResult([]);setStatus('');try{const {data,error}=await supabase.rpc('preview_exact_equivalent_group_batch',{p_plans:plans});if(error)throw error;if(!validate(data))throw Error('Exact preview not verified.');setResult(data.results);setStatus('Reviewed complete group evidence. No financial rows changed.');}catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}};
 const apply=async()=>{if(!admin||!supabase||busy||!checked||result.length!==plans.length||!plans.length)return;setBusy(true);try{
  if(!await confirm({title:'Commit equivalent source groups only?',message:'Source and legacy memberships are separate, not paired. Exact source-only differences remain unresolved. All financial rows remain unchanged; all symbols commit together or roll back.',details:result.map(r=>r.symbol+': '+r.row_count+' executions; '+r.ledger_field_difference_count+' legacy differences'),confirmLabel:'Commit exact group evidence'}))return;
  const {data,error}=await supabase.rpc('commit_exact_equivalent_group_batch',{p_plans:plans});if(error)throw error;if(!validate(data))throw Error('Commit response not verified. Retain plan and review before retry.');
  setStatus('Exact group evidence committed; financial fingerprint unchanged. Read exact history again.');clear();await refresh();
 }catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}};
 const revoke=async(audit:Audit)=>{if(!admin||!supabase||busy||reason.trim().length<8||reason.trim().length>500)return;setBusy(true);try{
  if(!await confirm({title:'Revoke source evidence claim?',message:'The immutable evidence remains for audit. This removes the claim from the current exact reader without altering any trade, balance or holding.',variant:'danger',confirmLabel:'Revoke exact group evidence'}))return;
  const {data,error}=await supabase.rpc('revoke_exact_equivalent_group_evidence',{p_commit:audit.id,p_reason:reason.trim()});if(error)throw error;if(data!==true)throw Error('Revocation not verified.');setStatus('Source claim revoked; original evidence retained.');setReason('');await refresh();
 }catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}};
 if(!admin)return null;
 return <details className="border rounded p-3 mt-2" onToggle={e=>{if(e.currentTarget.open)void refresh().catch(x=>setStatus(formatUnknownError(x)));}}><summary className="text-sm font-medium">Commit equivalent execution-group evidence</summary>
  <p className="text-xs">Load only a previously reviewed JSON plan, never raw statements. Equivalent source/legacy rows remain separate sets. Date or monetary differences are source-only, excluded from verified gross coverage.</p>
  <label className="text-xs block">Reviewed equivalent-group JSON plan<input type="file" accept=".json,application/json" disabled={busy} onChange={e=>{const f=e.target.files?.[0];e.target.value='';if(f)void load(f);}}/></label>
  {plans.length>0&&<div className="text-xs"><p>{plans.length} symbols · {plans.reduce((n,p)=>n+p.events.length,0)} executions · cash remains {maskBalance(plans[0].expected_cash+' SAR')}</p>
  <label className="block"><input type="checkbox" checked={checked} disabled={busy} onChange={e=>{setChecked(e.target.checked);setResult([]);}}/> I verified source facts, current ledger and private backup.</label>
  <button type="button" className="btn-secondary" disabled={!checked||busy||!!result.length} onClick={()=>void preview()}>Preview equivalent group evidence</button>
  {result.length>0&&<><ul>{result.map(r=><li key={r.id}>{r.symbol}: {r.row_count} executions · {r.ledger_field_difference_count? 'Source-only; '+r.ledger_field_difference_count+' legacy differences':'Aligned gross source'} · {maskBalance(r.fifo_realized_exact_usd+' USD')} · unclassified SAR {maskBalance(r.unclassified_difference_sar)}</li>)}</ul><button type="button" className="btn-primary" disabled={busy||!checked} onClick={()=>void apply()}>Commit reviewed group evidence</button></>}
  </div>}
  {audits.length>0&&<><label className="block text-xs">Reason for revocation<input className="input-base w-full" value={reason} onChange={e=>setReason(e.target.value)} maxLength={500} disabled={busy}/></label>{audits.map(a=><p className="text-xs" key={a.id}>{a.symbol}: {a.revoked?'Revoked':'Source evidence recorded'} {!a.revoked&&<button type="button" disabled={busy||reason.trim().length<8} onClick={()=>void revoke(a)}>Revoke {a.symbol} source claim</button>}</p>)}</>}
  {status&&<p role="status" className="text-xs">{status}</p>}
 </details>;
}
