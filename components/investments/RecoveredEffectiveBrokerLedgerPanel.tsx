import {useContext,useEffect,useState} from 'react';
import {AuthContext} from '../../context/AuthContext';import {usePrivacyMask} from '../../context/PrivacyContext';import {supabase} from '../../services/supabaseClient';
import {decimalRational,rational,renderDisplay} from '../../services/exactVerifiedRealizedProjection';
type R=Record<string,unknown>;
const str=(x:unknown)=>typeof x==='string'?x:'';
const decimal=(x:unknown)=>typeof x==='string'&&/^-?\d+(\.\d+)?$/.test(x);
const fraction=(x:unknown)=>{if(!x||typeof x!=='object'||!('n' in x)||!('d' in x)||typeof x.n!=='string'||typeof x.d!=='string')throw Error('missing exact rational');return rational(BigInt(x.n),BigInt(x.d));};
const exact=(x:unknown)=>{try{const a=typeof x==='string'?decimalRational(x):fraction(x);let n=a.n<0n?-a.n:a.n;let v=(n/a.d).toString();let rem=n%a.d,f='';for(let i=0;i<18&&rem;i++){rem*=10n;f+=String(rem/a.d);rem%=a.d;}return rem?String(a.n)+'/'+String(a.d):(a.n<0n?'-':'')+v+(f?'.'+f:'');}catch{return 'N/A';}};
const valid=(r:R)=>r.status==='verified_complete_effective_broker_source_ledger'&&r.authoritative_effective_ledger===true&&r.economic_source_ledger_closed===true&&r.raw_audit_preserved===true&&r.current_roi_available===false&&Array.isArray(r.source_rows)&&Array.isArray(r.new_receipt_rows)&&Array.isArray(r.unsupported_raw_ids)&&['net_capital_sar','statement_cash_sar','historical_receipts_sar','residual_sar','later_receipts_sar','current_cash_sar','historical_dividends_sar'].every(k=>decimal(r[k]));
function Ledger({row}:{row:R}){
 const {maskBalance,maskSensitive}=usePrivacyMask();const [page,setPage]=useState(0),[filter,setFilter]=useState(''),[opened,setOpened]=useState(false);
 const money=(x:unknown)=>maskBalance(exact(x)+' SAR');const rows=(row.source_rows as R[]).filter(r=>!filter||str(r.symbol).toUpperCase().includes(filter.toUpperCase())||str(r.kind).includes(filter.toLowerCase()));const recent=(row.new_receipt_rows as R[]).filter(r=>!filter||str(r.symbol).toUpperCase().includes(filter.toUpperCase())||'dividend'.includes(filter.toLowerCase()));const items:R[]=[...rows,...recent.map(r=>({...r,date:r.owner_reported_date,kind:'owner-reported dividend',native_signed_sar:r.amount_sar}))],size=30,start=page*size;
 return <article className="space-y-2 bg-white rounded-lg p-3">
  <p className="font-semibold">Authoritative economic broker ledger · {String(row.canonical_trade_count)} trades · {String(row.historical_symbols)} historical symbols · {String(row.current_positions)} current holdings</p>
  <p>{String(row.capital_members)} verified capital source members; net external capital {money(row.net_capital_sar)}. {String(row.raw_trade_count)} original trade rows retained, {String(row.unsupported_raw_count)} unsupported legacy trades excluded from economic projection.</p>
  <p>Source statement cash {money(row.statement_cash_sar)} + historical receipt {money(row.historical_receipts_sar)} + observed residual {money(row.residual_sar)} + later receipt {money(row.later_receipts_sar)} = <strong>confirmed current cash {money(row.current_cash_sar)}</strong>.</p>
  <p>Historical dated gain {money(row.historical_gain)} · ROI {maskBalance(renderDisplay(fraction(row.historical_roi_percent),2)+'%')} (display only), exact {maskBalance(exact(row.historical_roi_percent)+'%')}. Current equity mark and current ROI unavailable.</p>
  <p>Original source statement through {maskSensitive?'••••':String(row.statement_through)}; later owner-reported receipts separately identified. Older bank origin relationships under review, not assumed.</p>
  <details open={opened} onToggle={e=>{setOpened(e.currentTarget.open);}}><summary className="cursor-pointer font-semibold">Canonical source transaction log ({String((row.source_rows as R[]).length+(row.new_receipt_rows as R[]).length)} occurrences)</summary>
  <label className="block mt-2 text-xs">Filter symbol/type<input className="w-full border border-slate-300 rounded-lg p-2" value={filter} onChange={e=>{setFilter(e.target.value);setPage(0)}}/></label>
  <div className="space-y-2 mt-2 text-xs">{items.slice(start,start+size).map((i,j)=><div key={String(i.source_hash??i.source_identity??j)} className="rounded-lg bg-slate-50 p-2 min-w-0 break-words">
   <p className="font-semibold">{maskSensitive?'••••':String(i.date??'')} · {String(i.kind)} {maskSensitive?'••••':String(i.symbol??'')}</p>
   <p>Native source cash {money(i.native_signed_sar)} {i.source_running_sar!==undefined?<>· statement running cash {money(i.source_running_sar)}</>:null}</p>
   {i.original_qty!==null&&i.original_qty!==undefined?<p>Original source quantity {exact(i.original_qty)} @ {exact(i.original_price)} {String(i.original_price_currency??'')}</p>:null}
   {i.effective_execution&&typeof i.effective_execution==='object'?<p>Effective normalized quantity {exact((i.effective_execution as R).quantity)} @ {exact((i.effective_execution as R).price)}</p>:null}
   {i.reversal_is_not_trade===true?<p>Explicit source cash reversal; no share quantity or additional trade.</p>:null}
   {i.kind==='owner-reported dividend'?<p>Owner-reported receipt; cash effect {money(i.cash_effect_sar)}, not an inferred fee or FX.</p>:null}
   </div>)}</div><div className="flex items-center gap-2 flex-wrap mt-2"><button type="button" disabled={page===0} onClick={()=>setPage(x=>x-1)} className="border rounded p-1">Previous</button><span>{items.length?start+1:0}–{Math.min(start+size,items.length)} of {items.length}</span><button type="button" disabled={start+size>=items.length} onClick={()=>setPage(x=>x+1)} className="border rounded p-1">Next</button></div></details>
  <details><summary className="cursor-pointer">Preserved unsupported raw trade audit ({String(row.unsupported_raw_count)})</summary><p>Unsupported original corporate-action history remains in the audit only. Canonical statement execution/source cash authority replaces its economic effect.</p>{(row.unsupported_raw_ids as string[]).map(id=><p className="text-xs break-all" key={id}>{maskSensitive?'••••':id}</p>)}</details>
 </article>
}
export default function RecoveredEffectiveBrokerLedgerPanel(){const auth=useContext(AuthContext),{maskSensitive}=usePrivacyMask();return auth?.user?.id&&auth.isAdmin===true&&auth.isApproved===true&&!maskSensitive?<OwnerRecoveredEffectiveBrokerLedgerPanel key={auth.user.id}/>:null;}
function OwnerRecoveredEffectiveBrokerLedgerPanel(){
 const auth=useContext(AuthContext),uid=auth?.user?.id;const [rows,setRows]=useState<R[]>([]);
 useEffect(()=>{let active=true;setRows([]);if(uid&&supabase)void supabase.rpc('read_my_recovered_effective_broker_ledger').then(({data,error})=>{if(active&&!error&&Array.isArray(data))setRows(data as R[]);});return()=>{active=false;};},[uid]);if(!rows.length)return null;
 return <section aria-label="Canonical broker economic transaction ledger" className="rounded-xl border border-indigo-200 bg-indigo-50/50 p-3 text-sm min-w-0 break-words space-y-2"><h3 className="font-semibold">Canonical economic transaction ledger</h3>{rows.map((r,i)=>valid(r)?<Ledger key={String(r.review_id??i)} row={r}/>:<p key={i} role="alert">Source ledger or raw audit changed; no canonical values substituted.</p>)}</section>;
}
