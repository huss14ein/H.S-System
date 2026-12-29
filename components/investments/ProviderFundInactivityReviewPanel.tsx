import {useContext,useEffect,useState} from 'react';
import {AuthContext} from '../../context/AuthContext';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {supabase} from '../../services/supabaseClient';
type R=Record<string,unknown>;
const exact=(v:unknown)=>typeof v==='string'&&/^-?\d+(\.\d+)?$/.test(v)?v.replace(/^(-?\d+)(\.\d+)?$/,(_,w:string,f?:string)=>w.replace(/\B(?=(\d{3})+(?!\d))/g,',')+(f??'')):'N/A';
const rows=(v:unknown)=>Array.isArray(v)?v.filter(x=>x&&typeof x==='object') as R[]:[];
export default function ProviderFundInactivityReviewPanel(){
 const auth=useContext(AuthContext),uid=auth?.user?.id,owner=auth?.isAdmin===true,{maskBalance,maskSensitive}=usePrivacyMask(),[state,setState]=useState<{owner:string;rows:R[]}>({owner:'',rows:[]});
 useEffect(()=>{let alive=true;setState({owner:'',rows:[]});if(!uid||!owner||!supabase)return;void supabase.rpc('read_my_provider_fund_inactivity_reviews').then(({data,error})=>{if(alive)setState({owner:uid,rows:error?[]:rows(data)});});return()=>{alive=false;};},[uid,owner]);
 const reports=state.owner===uid?state.rows:[];if(!owner||!reports.length)return null;
 const money=(v:unknown)=>maskBalance(exact(v)+' SAR'),unit=(v:unknown)=>maskBalance(exact(v));
 return <section aria-label="Reviewed annual inactive fund source scope" className="rounded-xl border border-indigo-200 bg-white p-3 min-w-0 break-words space-y-2 text-sm">
 <h3 className="font-semibold">Reviewed annual fund inactivity · الصناديق بدون عمليات خلال السنة</h3>
 {reports.map((r,i)=><article key={String(r.review_id??i)} className="space-y-2">{r.status!=='reviewed_owner_attested_fund_inactivity'||r.financial_posting!==false||r.source_exclusive!==true||r.annual_roi_available!==false?<p>Source inactivity review stale or held.</p>:<>
 <p>Owner explicitly confirmed no purchases, sales or distributions for the listed funds in {String(r.year)}, through source observation {maskSensitive?'••••':String(r.observed_date)}. Provider fetch time {maskSensitive?'••••':String(r.provider_fetch_as_of)} is not a printed opening valuation.</p>
 {rows(r.rows).map(f=><section key={String(f.symbol)} className="rounded-lg border p-2 space-y-1">
 <h4 className="font-semibold">{maskSensitive?'••••':String(f.label)} · {maskSensitive?'••••':String(f.symbol)}</h4>
 <p>Owner-confirmed {String(r.year)} source purchases {money(f.source_purchase_amount)} · sales {money(f.source_sale_amount)} · distributions {money(f.source_distribution_amount)}</p>
 <p>Exact observed units {unit(f.source_current_units)} · provider cost {money(f.source_current_reported_cost)} · provider mark {money(f.source_current_mark)}</p>
 <p>Conditional derived Jan1 units {unit(f.conditional_derived_opening_units)} · reported cost {money(f.conditional_derived_opening_reported_cost)}. Assumes no other nontrade unit or basis changes; opening units/cost/market mark not independently printed.</p>
 <p>Latest visible pre-period purchase {maskSensitive?'••••':String(f.latest_visible_purchase_date)} · {money(f.latest_visible_purchase_amount)} · displayed price {money(f.latest_visible_purchase_display_price)}. Not a complete prior-year history.</p>
 {rows(f.legacy_audit_rows).length>0&&<details><summary className="cursor-pointer font-medium">Legacy raw rows excluded from {String(r.year)} source economics ({rows(f.legacy_audit_rows).length})</summary>{rows(f.legacy_audit_rows).map(x=><p key={String(x.id)}>{maskSensitive?'••••':String(x.legacy_date)} · legacy {String(x.legacy_type)}-like row · raw units {unit(x.legacy_quantity)} · amount {money(x.legacy_amount)} · {x.portfolio_linked?'portfolio-linked':'unlinked account row'}. Contradicts owner-confirmed no activity; not counted as purchase, sale, spending, distribution or funding. Original audit retained, no deletion or reparenting.</p>)}</details>}
 </section>)}
 <p>Source inactivity reconciled for the owner-confirmed operations only. Other transfers, nontrade unit/basis events and independent opening NAV are not inferred. No annual ROI, aggregate ROI or cash posting.</p>
 </>}</article>)}
 </section>;
}
