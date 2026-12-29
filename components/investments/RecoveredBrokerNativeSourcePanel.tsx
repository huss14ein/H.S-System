import {DataContext} from '../../context/DataContext';
import {useContext,useEffect,useState} from 'react';
import {AuthContext} from '../../context/AuthContext';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {supabase} from '../../services/supabaseClient';
import {addR,decimalRational,divR,mulR,rational,renderDisplay,subR,type Rational} from '../../services/exactVerifiedRealizedProjection';
type Row=Record<string,unknown>;
function parse(v:unknown):Rational {if(typeof v==='string')return decimalRational(v);if(v&&typeof v==='object'&&'n' in v&&'d' in v&&typeof v.n==='string'&&typeof v.d==='string'&&/^-?[0-9]+$/.test(v.n)&&/^[0-9]+$/.test(v.d))return rational(BigInt(v.n),BigInt(v.d));throw Error('Exact source fraction unavailable');}
function exact(v:unknown):string{const r=parse(v);let n=r.n<0n?-r.n:r.n;let w=(n/r.d).toString().replace(/\B(?=(\d{3})+(?!\d))/g,',');let rem=n%r.d;let f='';for(let i=0;i<18&&rem;i++){rem*=10n;f+=(rem/r.d).toString();rem%=r.d;}if(rem)return r.n.toString()+'/'+r.d.toString();return (r.n<0n?'-':'')+w+(f?'.'+f:'');}
// Compare only the exact values used in the same independently reviewed dated mark.
export function buildReviewedBrokerComparison(r:Row) {
 try {
  const capital=parse(r.net_capital),value=addR(parse(r.equities),parse(r.owner_cash)),gain=parse(r.gain);
  const eq=(a:Rational,b:Rational)=>a.n*b.d===b.n*a.d;
  if(capital.n<=0n||value.n<0n||!eq(subR(value,capital),gain)||!eq(mulR(divR(gain,capital),rational(100n)),parse(r.roi_percent)))return null;
  const max=capital.n*value.d>=value.n*capital.d?capital:value;
  const width=(a:Rational)=>renderDisplay(mulR(divR(a,max),rational(100n)),4)+'%';
  return {capital,value,gain,capitalWidth:width(capital),valueWidth:width(value)};
 }catch{return null;}
}
export function BrokerDatedValueComparison({row,hidden}:{row:Row;hidden:boolean}){
 const comparison=buildReviewedBrokerComparison(row);if(!comparison)return null;
 // Do not mount numeric labels, geometry or relative performance colors while masked.
 if(hidden)return <p className="text-xs text-slate-600" role="status">Dated capital/value comparison hidden for privacy.</p>;
 const amount=(r:Rational)=>exact({n:r.n.toString(),d:r.d.toString()})+' SAR';
 const entries=[{label:'Net external capital',value:comparison.capital,width:comparison.capitalWidth,style:'bg-indigo-500'},{label:'Dated portfolio value',value:comparison.value,width:comparison.valueWidth,style:'bg-slate-500'}];
 return <figure aria-label="Dated capital versus portfolio value" className="rounded-xl border border-slate-200 bg-slate-50 p-3 space-y-3 min-w-0">
  <figcaption className="space-y-1"><h4 className="font-semibold text-slate-900">Capital vs dated portfolio value</h4><p className="text-xs text-slate-600">Same owner mark date only: verified equities + cash used in the dated ROI. Not current equity value or consolidated ROI.</p></figcaption>
  <dl className="space-y-3">{entries.map(e=><div key={e.label} className="space-y-1"><div className="flex flex-wrap justify-between gap-x-2 gap-y-1"><dt className="text-slate-700">{e.label}</dt><dd className="font-semibold tabular-nums text-slate-900 break-all">{amount(e.value)}</dd></div><div aria-hidden="true" className="h-3 rounded-full bg-slate-200 overflow-hidden"><div className={'h-full rounded-full '+e.style} style={{width:e.width}}/></div></div>)}</dl>
  <p className="text-xs text-slate-600">Both bars share one SAR scale. Dated value less capital = <strong className="tabular-nums">{amount(comparison.gain)}</strong>.</p>
 </figure>;
}
const fields=['gross_deposits','gross_withdrawals','net_capital','source_cash','owner_cash','equities','fee','vat','dividends','neutral_cutoff_difference','realized_settled_before_explicit_charges','open_settled_basis','realized_after_known_charges','unrealized_source_basis','gain','roi_percent'];
function valid(r:Row):boolean{try{return r.status==='reviewed_recovered_dated_source_economics'&&r.historical_only===true&&r.financial_posting===false&&r.original_identity_restored===false&&fields.every(f=>{parse(r[f]);return true;});}catch{return false;}}
export default function RecoveredBrokerNativeSourcePanel(){const auth=useContext(AuthContext),{maskSensitive}=usePrivacyMask();return auth?.user?.id&&auth.isAdmin===true&&auth.isApproved===true&&!maskSensitive?<OwnerRecoveredBrokerNativeSourcePanel key={auth.user.id}/>:null;}
function OwnerRecoveredBrokerNativeSourcePanel(){
 const auth=useContext(AuthContext),uid=auth?.user?.id, finances=useContext(DataContext)?.data;const {maskBalance,maskSensitive}=usePrivacyMask();
 const [rows,setRows]=useState<Row[]>([]);
 useEffect(()=>{let active=true;setRows([]);if(uid&&supabase)void supabase.rpc('read_my_recovered_broker_source_reviews').then(({data,error})=>{if(active&&!error&&Array.isArray(data))setRows(data as Row[]);});return()=>{active=false};},[uid]);
 if(!rows.length)return null;
 const money=(r:Row,f:string)=>maskBalance(exact(r[f])+' SAR');
 return <section aria-label="Reviewed recovered broker source economics" className="rounded-2xl border border-indigo-200 bg-indigo-50/50 p-3 shadow-sm w-full min-w-0 break-words text-sm">
 <h3 className="font-semibold text-slate-900">Reviewed broker source · dated economic ROI</h3>
 {(finances?.recoveredBankBrokerRoutes??[]).map(route=><p key={route.id} className="rounded-lg bg-white p-2 my-2" aria-label="Reviewed effective bank funding route">Effective bank funding: {maskSensitive?'••••':route.source_date} · {finances?.accounts.find(a=>a.id===route.effective_cash_account_id)?.name??'Source bank'} → {finances?.accounts.find(a=>a.id===route.broker_account_id)?.name??'Investment platform'} · {maskBalance(exact(route.amount_sar)+' SAR')}. Original reviewed broker row preserved; no new cash or capital.</p>)}
 {rows.map((r,i)=>valid(r)?<article key={i} className="bg-white rounded-xl p-3 my-2 min-w-0 text-xs space-y-1">
 <p className="font-semibold">Source through {maskSensitive?'••••':String(r.source_end)} · owner mark {maskSensitive?'••••':String(r.as_of_date)}</p>
 <p>{String(r.source_count)} source rows · {String(r.trade_count)} trades · {String(r.historical_symbol_count)} historical symbols · {String(r.current_position_count)} current positions matched</p>
 <p>{String(r.capital_members)} capital source members · {String(r.nontrade_occurrences)} native distribution/fee/VAT occurrences</p>
 <p>External deposits {money(r,'gross_deposits')} · withdrawals {money(r,'gross_withdrawals')}</p><p>Net external capital {money(r,'net_capital')}</p><p className="text-slate-600">Deposits less withdrawals; excludes returns.</p><BrokerDatedValueComparison row={r} hidden={maskSensitive}/>
 <p>Statement cash {money(r,'source_cash')} · owner cash {money(r,'owner_cash')}</p><p>Neutral cutoff difference {money(r,'neutral_cutoff_difference')} (not earnings or new capital)</p>
 <p>Realized settled trading before explicit charges {money(r,'realized_settled_before_explicit_charges')}</p><p>Separate fees {money(r,'fee')} · VAT {money(r,'vat')}</p><p>Realized after known charges {money(r,'realized_after_known_charges')}</p><p>Received dividends {money(r,'dividends')}</p>
 <p>Owner equity mark {money(r,'equities')} · open source-settled basis {money(r,'open_settled_basis')}</p><p>Unrealized against settled basis {money(r,'unrealized_source_basis')}</p>
 <p className="font-semibold">Gain/loss {money(r,'gain')} · ROI {maskBalance(renderDisplay(parse(r.roi_percent),2)+'%')} (display only)</p><p>Exact ROI {maskBalance(String(parse(r.roi_percent).n)+'/'+String(parse(r.roi_percent).d)+'%')}</p>
 <p>Historical dated source economics only. No bank routing or individual fee attribution inferred. New reviewed source identity; no production change or financial posting.</p>
 </article>:<p key={i}>Recovered source review stale or unavailable. No historical ROI substituted.</p>)}</section>;
}
