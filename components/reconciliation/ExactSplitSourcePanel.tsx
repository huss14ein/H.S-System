import {useContext,useState} from 'react';
import {AuthContext} from '../../context/AuthContext';
import {supabase} from '../../services/supabaseClient';
import {useConfirmAction} from '../../hooks/useConfirmAction';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {formatUnknownError} from '../../utils/formatUnknownError';
type Plan=Record<string,unknown>&{id:string;symbol:string;events:unknown[]};
type Preview={id:string;symbol:string;row_count:number;pre_split_quantity:string;post_split_quantity:string;final_quantity:string;gross_fifo_usd:string;wac_average:{numerator:string;denominator:string};existing_applied_event:boolean;ledger_field_difference_count:number};
type Audit={id:string;symbol:string;revoked:boolean;fresh:boolean;effective_date:string;adjusted_trading_date:string;ratio_numerator:string;ratio_denominator:string;source_through:string;legacy_field_difference_count:number;source_gross_fifo_usd:string;source_wac:{numerator:string;denominator:string};source_cash_sar:string;unclassified_sar:string;source_only:true;net_realized:'unavailable'};
const uuid=(x:unknown)=>typeof x==='string'&&/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/.test(x);
const hash=(x:unknown)=>typeof x==='string'&&/^[a-f0-9]{64}$/.test(x);
const dec=(x:unknown)=>typeof x==='string'&&/^\d+(\.\d+)?$/.test(x);
export default function ExactSplitSourcePanel(){
 const auth=useContext(AuthContext),confirm=useConfirmAction(),{maskBalance}=usePrivacyMask();
 const admin=String(auth?.userRole??'').toLowerCase()==='admin'&&!!auth?.user?.id;
 const [plan,setPlan]=useState<Plan|null>(null),[result,setResult]=useState<Preview|null>(null),[checked,setChecked]=useState(false),[busy,setBusy]=useState(false),[status,setStatus]=useState(''),[audits,setAudits]=useState<Audit[]>([]),[reason,setReason]=useState('');
 const clear=()=>{setPlan(null);setResult(null);setChecked(false);};
 const refresh=async()=>{if(!admin||!supabase)return;const {data,error}=await supabase.rpc('list_exact_split_source_evidence');if(error||!Array.isArray(data))throw Error('Split source list unavailable.');setAudits(data.filter((a:Audit)=>a.source_only===true&&a.net_realized==='unavailable'));};
 const load=async(f:File)=>{clear();setStatus('');setBusy(true);try{
  if(f.size>2000000)throw Error('Reviewed plan too large.');const p=JSON.parse(await f.text()),a=p?.action;
  if(!p||![p.id,p.account_id,p.portfolio_id,p.anchor_id].every(uuid)||typeof p.symbol!=='string'||!Array.isArray(p.events)||!p.events.length||typeof p.expected_cash!=='string'||!a||!dec(a.numerator)||!dec(a.denominator)||!hash(a.official_source_hash)||!['official_document_sha256','canonical_verified_fact_sha256'].includes(a.official_source_hash_kind)||typeof a.official_source_url!=='string'||!a.official_source_url.startsWith('https://')||!p.events.every((e:any)=>dec(e.quantity)&&dec(e.price)&&dec(e.cash_sar)))throw Error('Complete reviewed split source plan required.');
  setPlan(p);
 }catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}};
 const valid=(d:any)=>!!plan&&d?.ok===true&&d.id===plan.id&&d.symbol===plan.symbol&&d.row_count===plan.events.length&&d.financial_fingerprint_unchanged===true&&d.source_evidence_only===true&&d.ledger_mutated===false&&d.corporate_action_reapplied===false&&typeof d.pre_split_quantity==='string'&&typeof d.post_split_quantity==='string'&&typeof d.final_quantity==='string'&&typeof d.gross_fifo_usd==='string'&&typeof d.wac_average?.numerator==='string'&&typeof d.wac_average?.denominator==='string';
 const preview=async()=>{if(!admin||!supabase||!plan||!checked||busy)return;setBusy(true);setResult(null);setStatus('');try{
  const {data,error}=await supabase.rpc('preview_exact_split_source_commit',{p:plan});if(error)throw error;if(!valid(data))throw Error('Split-source preview not verified.');setResult(data);setStatus('Reviewed official split provenance. No corporate action or financial rows changed.');
 }catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}};
 const apply=async()=>{if(!admin||!supabase||!plan||!result||!checked||busy)return;setBusy(true);try{
  if(!await confirm({title:'Record split source provenance only?',message:'This records exact source proof only, not a split, re-split, trade, cash, lot, price or cost correction. Existing corporate events and financial rows remain unchanged.',details:[result.symbol+': '+result.pre_split_quantity+' → '+result.post_split_quantity+' entitlement; final '+result.final_quantity],confirmLabel:'Record split source proof'}))return;
  const {data,error}=await supabase.rpc('commit_exact_split_source_evidence',{p:plan});if(error)throw error;if(!valid(data))throw Error('Split proof commit not verified.');setStatus('Split source proof recorded only. Financial and action fingerprint unchanged.');clear();await refresh();
 }catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}};
 const revoke=async(a:Audit)=>{if(!admin||!supabase||busy||reason.trim().length<8||reason.trim().length>500)return;setBusy(true);try{
  if(!await confirm({title:'Revoke split source proof claim?',message:'Original proof stays in audit. No corporate event is reversed or reapplied; no financial record changes.',variant:'danger',confirmLabel:'Revoke split source proof'}))return;
  const {data,error}=await supabase.rpc('revoke_exact_split_source_evidence',{p_commit:a.id,p_reason:reason.trim()});if(error)throw error;if(data!==true)throw Error('Revocation not verified.');setReason('');setStatus('Split source claim revoked; original evidence retained.');await refresh();
 }catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}};
 if(!admin)return null;
 return <details className="border rounded p-3" onToggle={e=>{if(e.currentTarget.open)void refresh().catch(x=>setStatus(formatUnknownError(x)));}}><summary>Commit official split source provenance</summary>
 <p className="text-xs">Review exact original source executions and official ratio, effective and split-adjusted trading dates. Source evidence only; never re-split current holdings.</p>
 <label className="block text-xs">Reviewed split provenance JSON<input type="file" accept=".json,application/json" disabled={busy} onChange={e=>{const f=e.target.files?.[0];e.target.value='';if(f)void load(f);}}/></label>
 {plan&&<><label className="block text-xs"><input type="checkbox" checked={checked} disabled={busy} onChange={e=>{setChecked(e.target.checked);setResult(null);}}/> I verified official source, exact event units, current holdings and private backup.</label>
 <button type="button" disabled={!checked||busy||!!result} onClick={()=>void preview()}>Preview split source evidence</button>
 {result&&<div className="text-xs"><p>{result.symbol}: {result.pre_split_quantity} → {result.post_split_quantity} entitlement; final {result.final_quantity} · {result.existing_applied_event?'Existing applied event matched; no reapply':'No existing applied event; provenance only'}</p><p>Source-only exact gross FIFO: {maskBalance(result.gross_fifo_usd+' USD')}; WAC fraction {maskBalance(result.wac_average.numerator+'/'+result.wac_average.denominator)} USD/unit; legacy differences {result.ledger_field_difference_count}.</p><button type="button" disabled={busy||!checked} onClick={()=>void apply()}>Commit reviewed split provenance</button></div>}</>}
 {audits.length>0&&<><label className="block text-xs">Reason for split proof revocation<input value={reason} maxLength={500} onChange={e=>setReason(e.target.value)} disabled={busy}/></label>{audits.map(a=><p key={a.id} className="text-xs">{a.symbol}: {a.revoked?'Revoked':a.fresh?'Dated source proof recorded (ledger not corrected)':'Source proof stale — re-verify'} · effective {a.effective_date}; adjusted trading {a.adjusted_trading_date}; official ratio {a.ratio_numerator}:{a.ratio_denominator}; source through {a.source_through}. {a.fresh&&!a.revoked&&<span className="block break-words">Source-only exact gross FIFO: {maskBalance(a.source_gross_fifo_usd+' USD')}; WAC fraction {maskBalance(a.source_wac.numerator+'/'+a.source_wac.denominator+' USD/unit')}; source cash {maskBalance(a.source_cash_sar+' SAR')}; unclassified source-reference amount {maskBalance(a.unclassified_sar+' SAR')}. Legacy differing rows: {a.legacy_field_difference_count}. Net realized unavailable; not included in exact ledger gross totals.</span>} {!a.revoked&&<button type="button" disabled={busy||reason.trim().length<8} onClick={()=>void revoke(a)}>Revoke {a.symbol} source proof</button>}</p>)}</>}
 {status&&<p role="status" className="text-xs">{status}</p>}</details>;
}
