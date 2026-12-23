import {useContext,useEffect,useRef,useState} from 'react';
import {AuthContext} from '../../context/AuthContext';
import {DataContext} from '../../context/DataContext';
import {supabase} from '../../services/supabaseClient';
import {useConfirmAction} from '../../hooks/useConfirmAction';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {formatUnknownError} from '../../utils/formatUnknownError';
type Proof={id:string;symbol:string;review_hash:string;cash_delta:string;quantity?:string;fifo_realized_exact_usd?:string;wac_average?:{numerator:string;denominator:string};numeric_avg_cache_authoritative?:boolean;trade_differences?:number;lot_differences?:number;consumed_lots_retained_zero?:number};
const uuid=(x:string)=>/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i.test(x);
const hash=(x:unknown)=>typeof x==='string'&&/^[a-f0-9]{64}$/.test(x);
export default function ExactSplitLedgerCorrectionPanel(){
 const auth=useContext(AuthContext),ctx=useContext(DataContext),confirm=useConfirmAction(),{maskBalance}=usePrivacyMask();
 const admin=String(auth?.userRole??'').toLowerCase()==='admin'&&!!auth?.user?.id;
 const [mode,setMode]=useState<'apply'|'reverse'>('apply'),[source,setSource]=useState(''),[anchor,setAnchor]=useState(''),[reason,setReason]=useState(''),[checked,setChecked]=useState(false),[busy,setBusy]=useState(false),[proof,setProof]=useState<Proof>(),[status,setStatus]=useState(''),[reference,setReference]=useState('');
 const token=useRef(0);
 const invalidate=()=>{token.current++;setChecked(false);setProof(undefined);setBusy(false);setStatus('');};
 useEffect(()=>{invalidate();setReference('');return()=>{token.current++;};},[auth?.user?.id,admin]);
 const change=(set:(x:string)=>void)=>(x:string)=>{invalidate();set(x);};
 const ready=uuid(source)&&uuid(anchor)&&(mode==='apply'||reason.trim().length>=8);
 const preview=async()=>{if(!admin||!supabase||busy||!ready||!checked)return;const t=++token.current;setBusy(true);setProof(undefined);setStatus('');try{
  const id=crypto.randomUUID(),rpc=mode==='apply'?'preview_exact_split_ledger_correction':'preview_exact_split_ledger_reversal';
  const args=mode==='apply'?{p_source:source,p_anchor:anchor,p_request:id}:{p_correction:source,p_anchor:anchor,p_request:id,p_reason:reason.trim()};
  const{data,error}=await supabase.rpc(rpc,args);if(error)throw error;
  if(data?.ok!==true||data.id!==id||typeof data.symbol!=='string'||!hash(data.review_hash)||data.cash_delta!=='0'||(mode==='apply'&&(data.ledger_corrected!==false||data.corporate_action_reapplied!==false||typeof data.quantity!=='string'||typeof data.fifo_realized_exact_usd!=='string'||typeof data.wac_average?.numerator!=='string'||typeof data.wac_average?.denominator!=='string')))throw Error('Exact correction preview not verified.');
  if(t!==token.current)return;setProof(data);setStatus('Exact historical review prepared. No financial rows changed.');
 }catch(e){if(t===token.current)setStatus(formatUnknownError(e));}finally{if(t===token.current)setBusy(false);}};
 const apply=async()=>{if(!admin||!supabase||busy||!checked||!proof)return;const t=token.current,p=proof;setBusy(true);try{
  if(!await confirm({title:mode==='apply'?'Apply exact split ledger correction?':'Reverse exact split ledger correction?',message:'Only original execution fields and existing normalized FIFO lots are reviewed. No split reapplied, no cash/capital/quantity/market mark movement. Exact source rational basis retained.',confirmLabel:mode==='apply'?'Apply reviewed split correction':'Reverse reviewed split correction',variant:mode==='reverse'?'danger':undefined})||t!==token.current)return;
  const rpc=mode==='apply'?'commit_exact_split_ledger_correction':'reverse_exact_split_ledger_correction';
  const args=mode==='apply'?{p_source:source,p_anchor:anchor,p_request:p.id,p_review_hash:p.review_hash}:{p_correction:source,p_anchor:anchor,p_request:p.id,p_reason:reason.trim(),p_review_hash:p.review_hash};
  const{data,error}=await supabase.rpc(rpc,args);if(error)throw error;
  if(data?.ok!==true||data.cash_delta!=='0'||(mode==='apply'?(data.id!==p.id||data.ledger_corrected!==true):(data.source_only_restored!==true&&data.already_reversed!==true)))throw Error('Exact correction acknowledgement not verified; refresh before retry.');
  if(t===token.current){invalidate();if(mode==='apply')setReference(p.id);else setReference('');setStatus(mode==='apply'?'Split ledger correction applied. Cash, capital and current quantity unchanged.':'Audited split ledger reversal complete. Source-only evidence retained.');void ctx?.refreshData?.();}
 }catch(e){if(t===token.current)setStatus(formatUnknownError(e));}finally{setBusy(false);}};
 if(!admin)return null;
 return <section aria-label="Exact split ledger correction" className="border rounded p-3 space-y-2 text-xs"><h3 className="font-semibold">Exact split ledger correction</h3><p>Use active source evidence IDs and a current independently matched cash anchor. No file upload, no corporate action reapplication or inferred proceeds.</p>
 <label className="block">Action<select className="w-full" value={mode} disabled={busy} onChange={e=>{invalidate();setMode(e.target.value as 'apply'|'reverse');}}><option value="apply">Correct</option><option value="reverse">Reverse</option></select></label>
 <label className="block">{mode==='apply'?'Split source evidence ID':'Split correction ID'}<input className="block w-full" value={source} disabled={busy} autoComplete="off" onChange={e=>change(setSource)(e.target.value)}/></label>
 <label className="block">Current cash anchor ID<input className="block w-full" value={anchor} disabled={busy} autoComplete="off" onChange={e=>change(setAnchor)(e.target.value)}/></label>
 {mode==='reverse'&&<label className="block">Reversal reason<input className="block w-full" value={reason} maxLength={500} disabled={busy} onChange={e=>change(setReason)(e.target.value)}/></label>}
 <label className="block"><input type="checkbox" checked={checked} disabled={busy} onChange={e=>{token.current++;setProof(undefined);setChecked(e.target.checked);}}/> I reviewed the exact source evidence, current cash anchor and preserved current holding.</label>
 <button type="button" disabled={!ready||busy||!checked||!!proof} onClick={()=>void preview()}>Preview exact split correction</button>
 {proof&&<div className="break-words"><p>{proof.symbol}: cash delta 0. {mode==='apply'&&<>Current quantity {maskBalance(proof.quantity??'')}; source gross FIFO {maskBalance((proof.fifo_realized_exact_usd??'')+' USD')}; exact WAC fraction {maskBalance((proof.wac_average?.numerator??'')+'/'+(proof.wac_average?.denominator??'')+' USD/unit')}. {proof.trade_differences} raw trade changes, {proof.lot_differences} lot changes; {proof.consumed_lots_retained_zero} consumed lots retained at zero. {proof.numeric_avg_cache_authoritative===false?'Rational WAC is authoritative; legacy finite cache is not exact.':''}</>}</p><button type="button" disabled={busy||!checked} onClick={()=>void apply()}>Confirm reviewed split change</button></div>}
 {status&&<p role="status">{status}</p>}{reference&&<p className="break-all">Correction reference: {reference}</p>}</section>;
}
