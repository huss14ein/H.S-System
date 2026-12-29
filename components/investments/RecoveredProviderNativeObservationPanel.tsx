import SourcePositionObservationDetails from './SourcePositionObservationDetails';
import RiyadPortfolioSnapshotPanel from './RiyadPortfolioSnapshotPanel';
import IssuerEquityWorkbookPanel from './IssuerEquityWorkbookPanel';
import ProviderFundInactivityReviewPanel from './ProviderFundInactivityReviewPanel';
import {useContext,useEffect,useState} from 'react';
import {AuthContext} from '../../context/AuthContext';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {supabase} from '../../services/supabaseClient';
import ProviderCashActivityReviewPanel from './ProviderCashActivityReviewPanel';
type Observation=Record<string,unknown>;
const names:Record<string,string>={local_brokerage:'Al Rajhi Capital · Saudi equities',asset_management:'Al Rajhi Capital · mutual funds',managed_report:'Mashorah · original provider report',international_brokerage:'Al Rajhi Capital · international',interactive_brokers:'Interactive Brokers',crowdfunding:'Al Rajhi Capital · crowdfunding'};
const exact=(v:unknown)=>typeof v==='string'&&/^-?\d+(\.\d+)?$/.test(v)?v.replace(/^(-?\d+)(\.\d+)?$/,(_,whole:string,fraction:string|undefined)=>whole.replace(/\B(?=(\d{3})+(?!\d))/g,',')+(fraction??'')):'N/A';
const obj=(v:unknown):Observation[]=>Array.isArray(v)?v.filter(x=>x&&typeof x==='object') as Observation[]:[];
export default function RecoveredProviderNativeObservationPanel(){const auth=useContext(AuthContext),{maskSensitive}=usePrivacyMask();return auth?.user?.id&&auth.isAdmin===true&&auth.isApproved===true&&!maskSensitive?<OwnerNativeObservations key={auth.user.id}/>:null;}
function OwnerNativeObservations(){
 const auth=useContext(AuthContext),uid=auth?.user?.id,admin=String(auth?.userRole??'').toLowerCase()==='admin';const {maskBalance,maskSensitive}=usePrivacyMask();
 const [rows,setRows]=useState<Observation[]>([]);
 useEffect(()=>{let active=true;setRows([]);if(uid&&admin&&supabase)void supabase.rpc('read_my_recovered_provider_native_observations').then(({data,error})=>{if(active&&!error&&Array.isArray(data))setRows(data as Observation[]);});return()=>{active=false;};},[uid,admin]);
 if(!admin)return null;if(!rows.length)return <><RiyadPortfolioSnapshotPanel/><IssuerEquityWorkbookPanel/></>;
 const money=(value:unknown,c='SAR')=>maskBalance(exact(value)+' '+c);
 const number=(v:unknown)=>maskBalance(exact(v));
 const sourceCurrent=(r:Observation)=>r.status==='source_native_dated_observation'&&(r.source_type==='local_brokerage'||r.source_type==='asset_management')&&r.financial_posting===false&&r.complete_roi_available===false;
 return <><section aria-label="Native provider source observations" className="rounded-2xl border border-indigo-200 bg-indigo-50/50 p-3 shadow-sm min-w-0 break-words space-y-2 text-sm">
  <h3 className="font-semibold text-slate-900">Native provider source observations</h3>
  <p className="text-xs">Provider-reconciled current position view. The latest independently confirmed native snapshot is authoritative only for its observed quantities, provider-reported cost, valuation and cash. Legacy book discrepancies are audit evidence, not additional positions or balances. Current source values are not a new accounting posting, and annual flow reconciliation and ROI remain held.</p>
  {rows.map((r,i)=><article className="rounded-xl bg-white p-3 text-xs space-y-1 min-w-0" key={String(r.observation_id??i)}>
    <h4 className="font-semibold">{names[String(r.source_type)]??'Provider source'}</h4>
    {r.status!=='source_native_dated_observation'?<p>Source-book crosswalk stale; no value substituted.</p>:<>
    {sourceCurrent(r)&&<p className="rounded-md bg-emerald-50 border border-emerald-200 p-2 font-medium">Reconciled current source · authoritative observed positions, not an adjustment to historical lots or transactions.</p>}
    <p>{r.time_basis==='provider_report_observation'?'Original report observation':'Provider fetch time (not market timestamp)'}: {maskSensitive?'••••':String(r.as_of)}</p>
    {typeof r.source_note_ar==='string'&&<p dir="rtl">{r.source_note_ar}</p>}
    {typeof r.source_total==='string'&&<p>Source total value {money(r.source_total)}{typeof r.source_market_value==='string'?<> · securities {money(r.source_market_value)}</>:null}{typeof r.source_cash==='string'?<> · cash {money(r.source_cash)}</>:null}</p>}
    {typeof r.source_blocked_cash==='string'&&<p>Source blocked cash {money(r.source_blocked_cash)} (not an additional balance)</p>}
    {typeof r.source_reported_cost_value==='string'&&<p>Source reported cost {money(r.source_reported_cost_value)}</p>}
    {typeof r.computed_market_less_source_cost==='string'&&<p>Source reported open P/L {money(r.source_reported_unrealized)} · market minus reported cost {money(r.computed_market_less_source_cost)} · difference {money(r.source_reported_minus_computed)}. Not lifetime ROI.</p>}
    {obj(r.native_cash).map(c=><p key={String(c.currency)}>Native cash {money(c.source_cash,String(c.currency))} · buying power {money(c.source_buying_power,String(c.currency))}</p>)}
    {r.shared_book_cash_not_attributed===true&&<p>Shared book cash is not allocated to this portfolio.</p>}
    {sourceCurrent(r)&&!!obj(r.positions).length&&<div aria-label="Reconciled current source positions" className="rounded-lg border border-emerald-200 p-2 space-y-2">
      <h5 className="font-semibold">{String(r.position_count)} source positions · current native view</h5>
      {obj(r.positions).map((p,j)=><article key={String(p.source_key??j)} className="rounded-lg bg-slate-50 p-2 min-w-0 break-words space-y-1">
        <p className="font-semibold">{maskSensitive?'••••':String(p.label??p.source_key)}</p>
        <p>Reconciled units {number(p.source_quantity)} · source value {money(p.source_market_value)}</p>
        <p>Source reported cost {money(p.source_reported_cost_value)} · displayed source average cost {money(p.source_reported_displayed_average_cost)}</p>
        <p>Source price {money(p.source_price)} (not a new trade or recalculated cost)</p>
        {p.native_currency==='SAR'&&typeof p.source_key==='string'&&typeof r.as_of==='string'&&<SourcePositionObservationDetails label={String(p.label??p.source_key)} symbol={p.source_key} observedAt={r.as_of} currency="SAR" quantity={p.source_quantity} average={p.source_reported_displayed_average_cost} price={p.source_price} value={p.source_market_value} cost={p.source_reported_cost_value} unrealized={p.source_reported_unrealized} bookQuantity={p.book_quantity} allowEquityScenario={r.source_type==='local_brokerage'}/>}
        <details><summary className="cursor-pointer">Legacy book quantity audit</summary><p>Book units {number(p.book_quantity)} · source less book {number(p.quantity_difference)}. Historical cause / FIFO not inferred.</p></details>
      </article>)}
    </div>}
    {!sourceCurrent(r)&&!!obj(r.positions).length&&<details className="rounded-lg border border-slate-200 p-2"><summary className="cursor-pointer font-semibold">{String(r.position_count)} native source positions · compare book quantities</summary>
      <div className="space-y-2 pt-2">{obj(r.positions).map((p,j)=><div key={String(p.source_key??j)} className="rounded-lg bg-slate-50 p-2 min-w-0 break-words">
        <p className="font-semibold">{maskSensitive?'••••':String(p.label??p.source_key)}</p>
        <p>Native report value {money(p.source_value)} · book currency {String(p.book_currency)}. No unit cost or allocated cash inferred.</p>
      </div>)}</div>
    </details>}
    {typeof r.disclaimer_ar==='string'&&r.disclaimer_ar&&<details><summary>Provider disclaimer</summary><p dir="rtl">{r.disclaimer_ar}</p></details>}
    </>}
  </article>)}
 </section><RiyadPortfolioSnapshotPanel/><IssuerEquityWorkbookPanel/><ProviderCashActivityReviewPanel/><ProviderFundInactivityReviewPanel/></>;
}
