import ExactCorporateReversalDispositionPanel from './ExactCorporateReversalDispositionPanel';
import {useContext,useRef,useState} from 'react';
import {AuthContext} from '../../context/AuthContext';
import {supabase} from '../../services/supabaseClient';
import {useConfirmAction} from '../../hooks/useConfirmAction';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {formatUnknownError} from '../../utils/formatUnknownError';
import {readCorporateCashSourceHistory,type CorporateCashHistory} from '../../services/corporateCashSourceHistory';
type Plan=Record<string,unknown>&{id:string;symbol:string;events:unknown[]};
type Proof={id:string;symbol:string;currency:'SAR';source_buy_debits_sar:string;source_sell_credits_sar:string;source_reversal_debits_sar:string;source_net_cash_sar:string;source_through:string;owner_zero_confirmed_date:string;raw_trade_count:number;reversal_count:number;unmatched_legacy_count:number;source_only:true;fifo:'unavailable';net_realized:'unavailable';roi:'unavailable';fresh?:boolean;revoked?:boolean};
const decimal=(x:unknown)=>typeof x==='string'&&/^-?\d+(\.\d+)?$/.test(x);
const isProof=(x:any):x is Proof=>!!x&&x.currency==='SAR'&&x.source_only===true&&x.fifo==='unavailable'&&x.net_realized==='unavailable'&&x.roi==='unavailable'&&[x.source_buy_debits_sar,x.source_sell_credits_sar,x.source_reversal_debits_sar,x.source_net_cash_sar].every(decimal)&&typeof x.id==='string'&&typeof x.symbol==='string'&&typeof x.source_through==='string'&&typeof x.owner_zero_confirmed_date==='string'&&[x.raw_trade_count,x.reversal_count,x.unmatched_legacy_count].every(Number.isSafeInteger);
export default function ExactCorporateCashSourcePanel(){
 const auth=useContext(AuthContext);
 const admin=String(auth?.userRole??'').toLowerCase()==='admin'&&!!auth?.user?.id;
 return admin?<CorporateSourceOwnerPanel key={auth!.user!.id}/>:null;
}
function CorporateSourceOwnerPanel(){
 const auth=useContext(AuthContext),confirm=useConfirmAction(),{maskBalance}=usePrivacyMask();
 const admin=String(auth?.userRole??'').toLowerCase()==='admin'&&!!auth?.user?.id;
 const [plan,setPlan]=useState<Plan|null>(null),[result,setResult]=useState<Proof|null>(null),[checked,setChecked]=useState(false),[busy,setBusy]=useState(false),[status,setStatus]=useState(''),[audits,setAudits]=useState<Proof[]>([]),[reason,setReason]=useState('');
 const [history,setHistory]=useState<{id:string;detail:CorporateCashHistory}|null>(null),[historyStatus,setHistoryStatus]=useState('');
 const generation=useRef(0);
 const clearHistory=()=>{generation.current++;setHistory(null);setHistoryStatus('');};
 const clear=()=>{setPlan(null);setResult(null);setChecked(false);};
 const refresh=async()=>{clearHistory();if(!admin||!supabase)return;const {data,error}=await supabase.rpc('list_exact_corporate_cash_source');if(error||!Array.isArray(data))throw Error('Corporate cash evidence list unavailable.');if(!data.every(isProof))throw Error('Invalid source cash evidence.');setAudits(data);};
 const viewHistory=async(a:Proof)=>{
  clearHistory();const token=generation.current;setHistoryStatus('Loading source history…');
  try{
   if(!admin||!supabase||a.fresh!==true||a.revoked!==false)throw Error('Source history unavailable.');
   // Existing owner-RLS-protected immutable evidence, no raw legacy rows or other accounts.
   const {data,error}=await supabase.from('exact_corporate_cash_source_evidence').select('id,source_events,unmatched_legacy_ids').eq('id',a.id).single();
   const latest=await supabase.rpc('list_exact_corporate_cash_source');
   if(token!==generation.current)return;
   if(error||latest.error||!Array.isArray(latest.data)||!latest.data.every(isProof))throw Error('Source history unavailable.');
   setAudits(latest.data);
   const matches=latest.data.filter((p:Proof)=>p.id===a.id&&p.symbol===a.symbol);
   const detail=matches.length===1?readCorporateCashSourceHistory(matches[0],data):null;
   if(!detail)throw Error('Source history stale or incomplete — review required.');
   setHistory({id:a.id,detail});setHistoryStatus('');
  }catch{if(token===generation.current){setHistory(null);setHistoryStatus('Source history unavailable or stale — review required.');}}
 };
 const load=async(f:File)=>{clear();setBusy(true);setStatus('');try{if(f.size>2000000)throw Error('Reviewed plan too large.');const p=JSON.parse(await f.text());if(!p||typeof p.id!=='string'||typeof p.symbol!=='string'||!Array.isArray(p.events)||!p.events.length||typeof p.expected_cash!=='string'||p.completeness!=='reviewed_all_statement_symbol_labelled_cash'||typeof p.owner_confirmation_hash!=='string'||!p.events.every((e:any)=>decimal(e.signed_sar)&&decimal(e.opening_sar)&&decimal(e.closing_sar)))throw Error('Complete reviewed statement cash plan required.');setPlan(p);}catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}};
 const valid=(d:any)=>!!plan&&isProof(d)&&d.id===plan.id&&d.symbol===plan.symbol&&d.raw_trade_count+d.reversal_count===plan.events.length&&(d as any).ok===true&&(d as any).ledger_mutated===false&&(d as any).financial_fingerprint_unchanged===true;
 const preview=async()=>{if(!admin||!supabase||!plan||!checked||busy)return;setBusy(true);setResult(null);setStatus('');try{const {data,error}=await supabase.rpc('preview_exact_corporate_cash_source',{p:plan});if(error)throw error;if(!valid(data))throw Error('Source-only cash preview not verified.');setResult(data);setStatus('Exact statement cash evidence previewed. No financial records changed.');}catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}};
 const apply=async()=>{if(!admin||!supabase||!plan||!result||!checked||busy)return;setBusy(true);try{if(!await confirm({title:'Record source-only corporate cash proof?',message:'No position, cash, trade, lot, corporate action or ROI changes. Reversal amount is cash evidence only and share quantity remains unknown.',confirmLabel:'Record source cash proof'}))return;const{data,error}=await supabase.rpc('commit_exact_corporate_cash_source',{p:plan});if(error)throw error;if(!valid(data))throw Error('Source cash commit not verified.');setStatus('Source cash evidence recorded. Financial rows unchanged.');clear();await refresh();}catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}};
 const revoke=async(a:Proof)=>{if(!admin||!supabase||busy||reason.trim().length<8)return;clearHistory();setBusy(true);try{if(!await confirm({title:'Revoke source-only cash evidence?',message:'Original evidence remains in audit. No financial record changes.',variant:'danger',confirmLabel:'Revoke source cash proof'}))return;const{data,error}=await supabase.rpc('revoke_exact_corporate_cash_source',{p_id:a.id,p_reason:reason.trim()});if(error)throw error;if(data!==true)throw Error('Revocation not verified.');setReason('');setStatus('Source cash claim revoked; original evidence retained.');await refresh();}catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}};
 const card=(a:Proof)=><div className="text-xs break-words"><p>{a.symbol}: zero shares owner-confirmed on {a.owner_zero_confirmed_date}; source through {a.source_through}. {a.raw_trade_count} raw source trades; {a.reversal_count} explicit cash reversals; {a.unmatched_legacy_count} unmatched historical book rows.</p><p>Buy debits {maskBalance(a.source_buy_debits_sar+' SAR')}; sell credits {maskBalance(a.source_sell_credits_sar+' SAR')}; reversal debits {maskBalance(a.source_reversal_debits_sar+' SAR')}.</p><p>Exact statement-labelled net cash flow: {maskBalance(a.source_net_cash_sar+' SAR')}. Cash evidence only, not realized P/L, FIFO or ROI. No share disposal inferred; not included in reconciled ledger totals. Separate fee attribution and quantity of the reversal are unverified.</p></div>;
 if(!admin)return null;
 return <details className="border rounded p-3" onToggle={e=>{if(e.currentTarget.open)void refresh().catch(x=>setStatus(formatUnknownError(x)));else clearHistory();}}><summary>Corporate reversal — source cash evidence only</summary><p className="text-xs">Record explicit statement cash movements for an owner-confirmed zero position without inferring any missing historical share disposition.</p><label className="block text-xs">Reviewed source cash JSON<input type="file" accept=".json,application/json" disabled={busy} onChange={e=>{const f=e.target.files?.[0];e.target.value='';if(f)void load(f);}}/></label>
 {plan&&<><label className="block text-xs"><input type="checkbox" checked={checked} disabled={busy} onChange={e=>{setChecked(e.target.checked);setResult(null);}}/> I independently verified all symbol-labelled statement cash, current owner-confirmed zero shares, unmatched records and private backup.</label><button type="button" disabled={busy||!checked||!!result} onClick={()=>void preview()}>Preview source cash evidence</button>{result&&<>{card(result)}<button type="button" disabled={busy||!checked} onClick={()=>void apply()}>Commit reviewed source cash evidence</button></>}</>}
 {audits.length>0&&<><label className="block text-xs">Reason for source cash revocation<input value={reason} maxLength={500} onChange={e=>setReason(e.target.value)} disabled={busy}/></label>{audits.map(a=><div key={a.id} className="border-t text-xs"><p>{a.symbol}: {a.revoked?'Revoked':a.fresh?'Historical source-only cash recorded':'Source cash proof stale — review required'}</p>{a.fresh&&!a.revoked&&<>{card(a)}<button type="button" disabled={busy} onClick={()=>void viewHistory(a)}>View {a.symbol} verified source history</button>{history?.id===a.id&&<div className="break-words" aria-label="Verified statement cash history"><p>Only verified statement-labelled rows appear below. Unmatched book rows ({history.detail.unmatchedCount}) are excluded here and preserved unchanged in the original ledger. Not verified sales or duplicates.</p><ul className="space-y-2">{history.detail.events.map(e=><li key={e.sequence}><p>{e.source_date} {e.source_time} · {e.kind==='corporate_reversal_cash'?'Corporate reversal cash — quantity unknown':e.kind==='buy'?'Source buy':'Source sell'}</p><p>{maskBalance(e.signed_sar+' SAR')}{e.quantity&&e.price_usd?(' · Raw source quantity '+maskBalance(e.quantity)+' @ '+maskBalance(e.price_usd+' USD')):''}</p></li>)}</ul><p>Symbol-labelled net cash only. Separate fee attribution unverified; not FIFO, realized P/L, ROI or a current cash balance.</p></div>}</>}{!a.revoked&&<button disabled={busy||reason.trim().length<8} onClick={()=>void revoke(a)}>Revoke {a.symbol} source cash</button>}</div>)}</>}
 {<ExactCorporateReversalDispositionPanel/>}{historyStatus&&<p role="status" className="text-xs">{historyStatus}</p>}{status&&<p role="status" className="text-xs">{status}</p>}</details>;
}
