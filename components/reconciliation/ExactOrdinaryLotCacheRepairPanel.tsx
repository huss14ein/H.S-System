import {useContext,useEffect,useRef,useState} from 'react';
import {AuthContext} from '../../context/AuthContext';
import {DataContext} from '../../context/DataContext';
import {supabase} from '../../services/supabaseClient';
import {useConfirmAction} from '../../hooks/useConfirmAction';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {formatUnknownError} from '../../utils/formatUnknownError';
type Proof={id:string;symbol:string;review_hash:string;cash_delta:string;quantity?:string;fifo_realized_exact_usd?:string;wac_average?:{numerator:string;denominator:string};lot_changes?:number;consumed_lots?:number};
const uuid=(x:string)=>/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i.test(x);
const hash=(x:unknown)=>typeof x==='string'&&/^[a-f0-9]{64}$/.test(x);
type ScopeLock={mode:'apply'|'reverse';source:string;anchor:string};
export default function ExactOrdinaryLotCacheRepairPanel({scopeLock}:{scopeLock?:ScopeLock}={}){
 const auth=useContext(AuthContext),ctx=useContext(DataContext),confirm=useConfirmAction(),{maskBalance}=usePrivacyMask();
 const admin=String(auth?.userRole??'').toLowerCase()==='admin'&&!!auth?.user?.id;
 const [mode,setMode]=useState<'apply'|'reverse'>(scopeLock?.mode??'apply'),[source,setSource]=useState(scopeLock?.source??''),[anchor,setAnchor]=useState(scopeLock?.anchor??''),[reason,setReason]=useState(''),[checked,setChecked]=useState(false),[busy,setBusy]=useState(false),[proof,setProof]=useState<Proof>(),[status,setStatus]=useState(''),[reference,setReference]=useState('');
 const token=useRef(0);
 const invalidate=()=>{token.current++;setChecked(false);setProof(undefined);setBusy(false);setStatus('');};
 useEffect(()=>{invalidate();setReference('');return()=>{token.current++;};},[auth?.user?.id,admin]);
 const change=(set:(x:string)=>void)=>(x:string)=>{invalidate();set(x);};
 const ready=uuid(source)&&uuid(anchor)&&(mode==='apply'||reason.trim().length>=8);
 const preview=async()=>{if(!admin||!supabase||busy||!ready||!checked)return;const t=++token.current;setBusy(true);setProof(undefined);setStatus('');try{
  const id=crypto.randomUUID(),rpc=mode==='apply'?'preview_exact_ordinary_lot_cache_repair':'preview_exact_ordinary_lot_cache_reversal';
  const args=mode==='apply'?{p_source:source,p_anchor:anchor,p_request:id}:{p_correction:source,p_anchor:anchor,p_request:id,p_reason:reason.trim()};
  const{data,error}=await supabase.rpc(rpc,args);if(error)throw error;
  if(data?.ok!==true||data.id!==id||typeof data.symbol!=='string'||!hash(data.review_hash)||data.cash_delta!=='0'||data.applied!==false||data.reverse!==(mode==='reverse')||(mode==='apply'&&(typeof data.quantity!=='string'||typeof data.fifo_realized_exact_usd!=='string'||typeof data.wac_average?.numerator!=='string'||typeof data.wac_average?.denominator!=='string')))throw Error('Exact correction preview not verified.');
  if(t!==token.current)return;setProof(data);setStatus('Exact historical review prepared. No financial rows changed.');
 }catch(e){if(t===token.current)setStatus(formatUnknownError(e));}finally{if(t===token.current)setBusy(false);}};
 const apply=async()=>{if(!admin||!supabase||busy||!checked||!proof)return;const t=token.current,p=proof;setBusy(true);try{
  if(!await confirm({title:mode==='apply'?'Apply exact ordinary lot correction?':'Reverse exact ordinary lot correction?',message:'Only existing FIFO lot cache and gross realized cache are corrected. Original trade rows, weighted average, cash, capital, current quantity and market mark remain unchanged.',confirmLabel:mode==='apply'?'Apply reviewed lot correction':'Reverse reviewed lot correction',variant:mode==='reverse'?'danger':undefined})||t!==token.current)return;
  const rpc=mode==='apply'?'commit_exact_ordinary_lot_cache_repair':'reverse_exact_ordinary_lot_cache_repair';
  const args=mode==='apply'?{p_source:source,p_anchor:anchor,p_request:p.id,p_review_hash:p.review_hash}:{p_correction:source,p_anchor:anchor,p_request:p.id,p_reason:reason.trim(),p_review_hash:p.review_hash};
  const{data,error}=await supabase.rpc(rpc,args);if(error)throw error;
  if(data?.ok!==true||data.cash_delta!=='0'||(data.id!==p.id||data.applied!==true||data.reverse!==(mode==='reverse')))throw Error('Exact correction acknowledgement not verified; refresh before retry.');
  if(t===token.current){invalidate();if(mode==='apply')setReference(p.id);else setReference('');setStatus(mode==='apply'?'Ordinary lot correction applied. Cash, capital and current quantity unchanged.':'Audited lot reversal complete. Source-only evidence retained.');void ctx?.refreshData?.();}
 }catch(e){if(t===token.current)setStatus(formatUnknownError(e));}finally{setBusy(false);}};
 if(!admin)return null;
 return <section aria-label="Exact ordinary lot correction" className="border rounded p-3 space-y-2 text-xs"><h3 className="font-semibold">Exact ordinary lot correction</h3><p>Use active source evidence IDs and a current independently matched cash anchor. No file upload, trade mutation or inferred proceeds. Weighted-average cost and FIFO lot basis are distinct.</p>
 <label className="block">Action<select className="w-full" value={mode} disabled={busy||!!scopeLock} onChange={e=>{invalidate();setMode(e.target.value as 'apply'|'reverse');}}><option value="apply">Correct</option><option value="reverse">Reverse</option></select></label>
 <label className="block">{mode==='apply'?'Ordinary source evidence ID':'Lot correction ID'}<input className="block w-full" value={source} readOnly={!!scopeLock} disabled={busy} autoComplete="off" onChange={e=>change(setSource)(e.target.value)}/></label>
 <label className="block">Current cash anchor ID<input className="block w-full" value={anchor} readOnly={!!scopeLock} disabled={busy} autoComplete="off" onChange={e=>change(setAnchor)(e.target.value)}/></label>
 {mode==='reverse'&&<label className="block">Reversal reason<input className="block w-full" value={reason} maxLength={500} disabled={busy} onChange={e=>change(setReason)(e.target.value)}/></label>}
 <label className="block"><input type="checkbox" checked={checked} disabled={busy} onChange={e=>{token.current++;setProof(undefined);setChecked(e.target.checked);}}/> I reviewed the exact source evidence, current cash anchor and preserved current holding.</label>
 <button type="button" disabled={!ready||busy||!checked||!!proof} onClick={()=>void preview()}>Preview exact lot correction</button>
 {proof&&<div className="break-words"><p>{proof.symbol}: cash delta 0. {mode==='apply'&&<>Current quantity {maskBalance(proof.quantity??'')}; source gross FIFO {maskBalance((proof.fifo_realized_exact_usd??'')+' USD')}; exact WAC fraction {maskBalance((proof.wac_average?.numerator??'')+'/'+(proof.wac_average?.denominator??'')+' USD/unit')}. {proof.lot_changes} lot changes; {proof.consumed_lots} consumed lots retained at zero. No trade changes.</>}</p><button type="button" disabled={busy||!checked} onClick={()=>void apply()}>Confirm reviewed lot change</button></div>}
 {status&&<p role="status">{status}</p>}{reference&&<p className="break-all">Correction reference: {reference}</p>}</section>;
}
