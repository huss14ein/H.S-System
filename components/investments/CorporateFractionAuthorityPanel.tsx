import {useState} from 'react';
import {useAuth} from '../../context/AuthContext';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {supabase} from '../../services/supabaseClient';

type Ratio={n:string;d:string};
type Offset={amount:string;currency:string;posting_date:string;page:string;ordinal:string};
type Authority={authority_id:string;state:string;cache_mutation:false;roi:'unavailable';
 symbol?:string;native_currency?:string;prior_cutoff?:string;prior_page?:string;prior_ordinal?:string;
 document_sha?:string;prior_cumulative_realized?:Ratio;incremental_fraction_realized?:Ratio;
 candidate_cumulative_realized?:Ratio;finite_realized_candidate?:string|null;prior_cache_matches_source?:boolean;
 receipt_count?:number;offset_count?:number;offset_complete?:boolean;offset_proof?:Offset[];
 posted_cash_mutation?:false;corporate_reversal_applied?:false};
const ratioValid=(x:unknown):x is Ratio=>{const r=x as Ratio;return !!r&&typeof r.n==='string'&&/^-?\d+$/.test(r.n)&&typeof r.d==='string'&&/^[1-9]\d*$/.test(r.d);};
const decimal=(x:unknown):x is string=>typeof x==='string'&&/^-?\d+(\.\d+)?$/.test(x);
const valid=(x:unknown):x is Authority=>{
 const r=x as Authority;if(!r||typeof r.authority_id!=='string'||!r.authority_id||r.cache_mutation!==false||r.roi!=='unavailable')return false;
 if(r.state==='stale_source_held')return true;
 return ['finite_cumulative_candidate_not_applied','exact_rational_cache_held','prior_cache_mismatch_held','basis_or_mark_held','offset_source_linked_corporate_cancellation_held'].includes(r.state)
 &&typeof r.symbol==='string'&&['SAR','USD'].includes(r.native_currency??'')&&typeof r.prior_cutoff==='string'
 &&typeof r.prior_page==='string'&&typeof r.prior_ordinal==='string'&&typeof r.document_sha==='string'&&/^[a-f0-9]{64}$/.test(r.document_sha)
 &&ratioValid(r.prior_cumulative_realized)&&ratioValid(r.incremental_fraction_realized)&&ratioValid(r.candidate_cumulative_realized)
 &&(r.finite_realized_candidate===null||decimal(r.finite_realized_candidate))&&typeof r.prior_cache_matches_source==='boolean'
 &&Number.isSafeInteger(r.receipt_count)&&r.receipt_count!>0&&Number.isSafeInteger(r.offset_count)&&r.offset_count!>=0&&r.offset_count!<=r.receipt_count!
 &&typeof r.offset_complete==='boolean'&&r.posted_cash_mutation===false&&r.corporate_reversal_applied===false
 &&Array.isArray(r.offset_proof)&&r.offset_proof.length===r.offset_count&&r.offset_proof.every(o=>decimal(o.amount)&&o.currency===r.native_currency&&typeof o.posting_date==='string'&&typeof o.page==='string'&&typeof o.ordinal==='string');
};
const format=(r?:Ratio)=>r?(r.d==='1'?r.n:r.n+' / '+r.d):'Unavailable';
const stateText:Record<string,string>={
 finite_cumulative_candidate_not_applied:'Exact finite candidate · not applied',
 exact_rational_cache_held:'Exact rational amount · cache precision held',
 prior_cache_mismatch_held:'Prior cache differs from independent source · held',
 basis_or_mark_held:'Prior basis or market mark unresolved · held',
 offset_source_linked_corporate_cancellation_held:'Posted offset source linked · corporate cancellation held',
 stale_source_held:'Source snapshot has changed · review required',
};
export default function CorporateFractionAuthorityPanel(){const a=useAuth(),{maskSensitive}=usePrivacyMask();return a.isAdmin&&a.isApproved===true&&a.user&&!maskSensitive?<OwnerFractionAuthority key={a.user.id}/>:null;}
function OwnerFractionAuthority(){
 const {maskBalance}=usePrivacyMask();const [rows,setRows]=useState<Authority[]|null>(null),[busy,setBusy]=useState(false),[status,setStatus]=useState('');
 const load=async()=>{if(!supabase||busy)return;setBusy(true);setStatus('');try{const r=await supabase.rpc('read_my_finova_ca_fraction_authorities');if(r.error||!Array.isArray(r.data)||!r.data.every(valid))throw Error('review unavailable');setRows(r.data);}catch{setRows(null);setStatus('Independent cumulative or offset source review unavailable. No financial posting.');}finally{setBusy(false);}};
 return <section aria-label="Corporate fraction cumulative realized and offset review" className="rounded-xl border p-4 space-y-3">
 <h2 className="text-lg font-semibold">Fractional settlement · cumulative realized review</h2>
 <p className="text-sm">Independent broker source before the action plus the exact native fractional gain is shown separately from lifetime ROI. Existing posted offset evidence does not cancel the issuer action. This review cannot change holdings, the cash ledger or realized cache.</p>
 <button className="btn-outline" type="button" disabled={busy} onClick={()=>void load()}>Read confirmed fraction and offset evidence</button>
 {status&&<p role="status">{status}</p>}{rows?.length===0&&<p>No independently confirmed cumulative or offset evidence. Current financial state unchanged.</p>}
 {rows?.map(r=><article className="rounded border p-3 space-y-2 break-words" key={r.authority_id}>
 <h3 className="font-semibold">{r.symbol??'Dated source'} · {stateText[r.state]}</h3>
 {r.state!=='stale_source_held'&&<>
 <p>Native {r.native_currency} · independent cumulative FIFO cutoff {r.prior_cutoff}, page {r.prior_page}, row {r.prior_ordinal}. Document fingerprint {r.document_sha?.slice(0,12)}.</p>
 <p>Prior cumulative realized {maskBalance(format(r.prior_cumulative_realized))} · Fractional realized {maskBalance(format(r.incremental_fraction_realized))} · Exact candidate cumulative {maskBalance(format(r.candidate_cumulative_realized))} {r.native_currency}.</p>
 <p>Finite cache candidate {maskBalance(r.finite_realized_candidate??'Unavailable')}; {r.prior_cache_matches_source?'Prior cache matches independent native source.':'Prior cache differs from source.'}</p>
 <p>Unique posted receipts {r.receipt_count} · Verified existing offsets {r.offset_count}. {r.offset_complete?'All original receipt amounts independently offset; cancellation still held.':'Complete posted offset evidence unavailable.'}</p>
 {r.offset_proof?.map(o=><p key={o.ordinal}>Native offset {maskBalance(o.amount)} {o.currency} · {o.posting_date} · page {o.page}, row {o.ordinal}.</p>)}
 </>}
 <p>No financial posting, cache update or action reversal. Current aggregate ROI unavailable.</p>
 </article>)}</section>;
}
