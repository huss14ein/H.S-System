import {useEffect,useState} from 'react';
import {useAuth} from '../../context/AuthContext';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {supabase} from '../../services/supabaseClient';
type Row=Record<string,unknown>;
const rows=(v:unknown):Row[]=>Array.isArray(v)?v.filter(x=>!!x&&typeof x==='object') as Row[]:[];
const exact=(v:unknown)=>typeof v==='string'&&/^-?(?:0|[1-9]\d*)(?:\.\d+)?$/.test(v)?v:'N/A';
export default function ManagedLifecyclePanel({allowEdit=true}:{allowEdit?:boolean}){const auth=useAuth();return auth.isAdmin&&auth.user?<OwnerManagedLifecycle key={auth.user.id} allowEdit={allowEdit}/>:null;}
function OwnerManagedLifecycle({allowEdit}:{allowEdit:boolean}){
 const {maskBalance,maskSensitive}=usePrivacyMask(),[data,setData]=useState<Row[]|null>(null),[busy,setBusy]=useState(false),[msg,setMsg]=useState(''),[reason,setReason]=useState('');
 const load=async()=>{if(!supabase)return;const r=await supabase.rpc('read_my_managed_lifecycle');if(r.error||!Array.isArray(r.data)){setData(null);return;}setData(rows(r.data));};
 useEffect(()=>{void load()},[]);
 const change=async(r:Row,reverse:boolean)=>{if(!supabase||busy)return;if(reverse&&!reason.trim()){setMsg('Explain the source review correction.');return;}if(!window.confirm(reverse?'Void the reviewed scope only? Original events remain.':'Accept this independently reviewed source scope? No money or trading order will be moved.'))return;setBusy(true);setMsg('');try{const rr=reverse?await supabase.rpc('void_my_managed_lifecycle',{p_id:r.id,reason,confirmed:true}):await supabase.rpc('commit_my_managed_lifecycle',{p_id:r.id,dg:r.digest,confirmed:true});setMsg(rr.error?rr.error.message:reverse?'Source review voided; original retained.':'Reviewed source ledger accepted. No raw financial postings.');await load()}finally{setBusy(false)}};
 if(maskSensitive)return <section aria-label="Managed portfolio source lifecycle"><h2>Managed portfolio source lifecycle</h2><p>Protected by privacy mask.</p></section>;
 const money=(v:unknown,c:unknown)=>maskBalance(exact(v)+(exact(v)==='N/A'?'':' '+String(c)));
 const fraction=(x:unknown)=>{const a=x as Row|null;return !a||exact(a.numerator)==='N/A'||exact(a.denominator)==='N/A'?'N/A':maskBalance(exact(a.numerator)+' / '+exact(a.denominator)+' % (exact ratio)')};
 return <section aria-label="Managed portfolio source lifecycle" className="rounded-xl border p-4 min-w-0 break-words space-y-3">
 <h2 className="font-semibold">Managed portfolio source lifecycle</h2>
 <p>Reviewed native funding, allocation and settlement events only. External bank counterpart and acquisition basis are separate; no new financial posting or consolidated ROI. Provider TWR is reported separately from simple period return: gain divided by opening NAV plus net deposits (and net incoming internal funding for an individual portfolio). Fees already reflected in source NAV are not subtracted twice.</p>
 {data===null?<p>Source unavailable; no assumed amounts.</p>:data.length===0?<p>No independently reviewed complete lifecycle yet; allocation, historical flows and ROI held.</p>:data.map(r=><article className="border rounded p-3 space-y-2" key={String(r.id)}>
 <p>{String(r.review_status)} · {String(r.status??'Scope held')}</p>
 {r.review_status==='held_stale_scope'?<p role="alert">Portfolio or ownership scope changed; source result held.</p>:<>
 <h3>{maskBalance(String(r.provider_key))} · {String(r.period_start)} to {String(r.cutoff)} ({String(r.currency)})</h3>
 {r.review_status==='voided'?<p>Voided source review: {String(r.void_reason)}. Original retained, not active.</p>:<><p>Native replay cash {money(r.cash,r.currency)} · external net funding {money(r.net_external_funding,r.currency)} · net fees {money(r.fees,r.currency)}.</p><p>Dated source NAV {money(r.closing_nav,r.currency)} · source gain {money(r.source_gain,r.currency)} · defined simple period return {fraction(r.simple_return_percent)}. Not annualized, no assumed acquisition cost.</p><p>Unresolved operations {String(r.unresolved_operations)}. Incomplete coverage leaves totals N/A. Cross-period operations require exact adjacent reviewed opening continuity; no repeat settlement.</p></>}
 {rows(r.portfolios).map(p=><div key={String(p.portfolio_id)} className="border rounded p-2"><h4>{maskBalance(String(p.label))}</h4><p>External deposits {money(p.deposit,r.currency)} · withdrawals {money(p.withdrawal,r.currency)} · transfer in {money(p.transfer_in,r.currency)} · transfer out {money(p.transfer_out,r.currency)} · fees {money(p.fees,r.currency)}.</p><p>Opening source cash {money(p.opening_cash,r.currency)} · replay cash {money(p.cash_replayed,r.currency)} · source closing cash {money(p.closing_cash,r.currency)}.</p><p>Source NAV {money(p.closing_nav,r.currency)} · same-date SAR mark {money(p.closing_mark_sar,'SAR')} · net funding {money(p.net_external_funding,r.currency)} (not acquisition basis).</p><p>Simple period return {fraction(p.simple_return_percent)} · independently reported provider TWR {money(p.reported_twr_percent,'%')} (same reviewed period, not calculated by Finova).</p></div>)}
 <details><summary>Original source events and settlement audit</summary>{rows(r.events).map((e,i)=><p key={i}>{String(e.date)} · {String(e.kind)} · {String(e.action)} · {money(e.amount,r.currency)} · {String(e.state_after)} · {maskBalance(String(e.operation_id))} · {maskBalance(String(e.source_ref))} · source ordinal {String(e.ordinal)}{e.peer_source?' · paired internal source leg':''}</p>)}</details>
 {allowEdit&&r.review_status==='awaiting_owner'?<button disabled={busy} className="border rounded p-2" onClick={()=>void change(r,false)}>Accept reviewed source ledger</button>:allowEdit&&r.review_status==='committed'?<div className="space-y-2"><label>Source correction reason<input className="border rounded w-full p-2" value={reason} onChange={e=>setReason(e.target.value)}/></label><button disabled={busy} className="border rounded p-2" onClick={()=>void change(r,true)}>Void reviewed source ledger</button></div>:null}
 </>}
 </article>)}{msg&&<p role="status">{msg}</p>}
 </section>
}
