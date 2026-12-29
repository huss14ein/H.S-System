import {useState} from 'react';
import {useAuth} from '../../context/AuthContext';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {useConfirmAction} from '../../hooks/useConfirmAction';
import {supabase} from '../../services/supabaseClient';

type SourceEvent=Record<string,unknown>;
type Projection={state:string;order_status:string;ordered_quantity:string;executed_quantity:string;remaining_quantity:string;unexecuted_disposed_quantity:string;reservation_reported:boolean;observed_unreleased_reservation:string|null;native_currency:string;cash_currency:string;fill_count:number;settlement_count:number;settled_source_cash_signed:string;source_native_fees:string;source_native_tax:string;source_cash_reversed:string;events:SourceEvent[];financial_posting:false;aggregate_roi_authority:false;execution_posting_state:string;reversal_state:string};
type Row={id:string;digest:string;symbol:string;provider:string;order_ref:string;side:'buy'|'sell';review_state:string;revision:number|null;projection:Projection;financial_posting:false};
const decimal=(v:unknown):v is string=>typeof v==='string'&&/^-?\d+(\.\d+)?$/.test(v);
const statusLabel=(v:string)=>v.replace(/_/g,' ');
function valid(x:unknown):x is Row{const r=x as Row,p=r?.projection;return !!r&&typeof r.id==='string'&&typeof r.digest==='string'&&/^[a-f0-9]{64}$/.test(r.digest)&&typeof r.symbol==='string'&&typeof r.provider==='string'&&typeof r.order_ref==='string'&&['buy','sell'].includes(r.side)&&['independently_reviewed_pending_acceptance','source_predecessor_held','dated_source_book_link_stale','accepted_source_only'].includes(r.review_state)&&r.financial_posting===false&&p?.state==='reviewed_market_order_source_journal'&&p.financial_posting===false&&p.aggregate_roi_authority===false&&p.execution_posting_state==='held_no_new_trade_or_cash'&&typeof p.order_status==='string'&&['SAR','USD'].includes(p.native_currency)&&['SAR','USD'].includes(p.cash_currency)&&[p.ordered_quantity,p.executed_quantity,p.remaining_quantity,p.unexecuted_disposed_quantity,p.settled_source_cash_signed,p.source_native_fees,p.source_native_tax,p.source_cash_reversed].every(decimal)&&typeof p.reservation_reported==='boolean'&&(p.observed_unreleased_reservation===null||decimal(p.observed_unreleased_reservation))&&Number.isSafeInteger(p.fill_count)&&p.fill_count>=0&&Number.isSafeInteger(p.settlement_count)&&p.settlement_count>=0&&Array.isArray(p.events)&&p.events.every(e=>e&&typeof e.event_ref==='string'&&typeof e.type==='string'&&typeof e.economic_date==='string'&&typeof e.observed_at==='string'&&typeof e.document_sha==='string'&&/^[a-f0-9]{64}$/.test(e.document_sha)&&Number.isSafeInteger(e.ordinal)&&Number.isSafeInteger(e.page));}
export default function MarketOrderSourceJournalPanel(){const a=useAuth(),{maskSensitive}=usePrivacyMask();return a.isAdmin&&a.isApproved===true&&a.user&&!maskSensitive?<OwnerJournal key={a.user.id}/>:null;}
function OwnerJournal(){
 const {maskBalance,maskSensitive}=usePrivacyMask();const confirm=useConfirmAction();const [rows,setRows]=useState<Row[]|null>(null),[busy,setBusy]=useState(false),[status,setStatus]=useState('');
 const load=async()=>{if(!supabase)return;const r=await supabase.rpc('read_my_finova_market_order_journal');if(r.error||!Array.isArray(r.data)||!r.data.every(valid)){setRows(null);throw Error();}setRows(r.data);};
 const refresh=async()=>{if(busy)return;setBusy(true);setStatus('');try{await load();}catch{setStatus('Reviewed order source journal unavailable. No financial posting or order submission.');}finally{setBusy(false);}};
 const accept=async(r:Row)=>{if(busy||!supabase||r.review_state!=='independently_reviewed_pending_acceptance')return;setBusy(true);setStatus('');try{
  if(!await confirm({title:'Accept reviewed source journal?',message:'Save the independently reviewed order source history only. No broker order, cash entry, trade, holding or ROI is created or changed.',confirmLabel:'Accept source journal only'}))return;
  const a=await supabase.rpc('accept_my_finova_market_order',{p_id:r.id,p_digest:r.digest});if(a.error||a.data?.financial_posting!==false||!['accepted_source_journal_only','already_accepted_source_only'].includes(a.data?.state))throw Error();await load();setStatus('Reviewed source journal accepted. No financial rows changed.');
 }catch{setStatus('Source review held: current predecessor, exact source membership or book identity must be refreshed. No financial posting.');}finally{setBusy(false);}};
 const num=(v:unknown)=>maskBalance(decimal(v)?v:'N/A');const text=(v:unknown)=>maskSensitive?'••••':String(v??'N/A');
 return <section aria-label="Reviewed ordinary market order source journal" className="rounded-xl border border-slate-200 p-3 space-y-3 min-w-0 break-words text-sm">
 <h3 className="font-semibold">Market orders · source journal</h3>
 <p>Record independently reviewed broker order history, including pending, partial fills, cancellations, completed settlements and cash reversals. Revisions are not additive. Only actual source occurrences are shown; reservation is not posted cash, and neither an order nor a cash reversal changes holdings. New trade and exact cash/lot posting remain held until separate financial authority is verified.</p>
 <button type="button" className="btn-outline" disabled={busy} onClick={()=>void refresh()}>Read reviewed market order sources</button>
 {status&&<p role="status">{status}</p>}{rows?.length===0&&<p>No independently reviewed market order sources.</p>}
 {rows?.map(r=>{const p=r.projection;return <article className="rounded-lg border p-3 space-y-2 min-w-0 break-words" key={r.id}>
 <h4 className="font-semibold">{text(r.symbol)} · {r.side} · {text(r.provider)} · {text(r.order_ref)}</h4>
 <p>{r.review_state==='independently_reviewed_pending_acceptance'?'Independently reviewed · awaiting source acceptance':r.review_state==='accepted_source_only'?'Accepted source history':statusLabel(r.review_state)} · {statusLabel(p.order_status)}{r.revision===null?' · pending revision':` · revision ${r.revision}`}</p>
 <p>Ordered {num(p.ordered_quantity)} · Executed {num(p.executed_quantity)} · Remaining {num(p.remaining_quantity)} · Unexecuted disposed {num(p.unexecuted_disposed_quantity)}.</p>
 <p>Observed unreleased reservation {p.reservation_reported?num(p.observed_unreleased_reservation)+' '+p.cash_currency:'Unavailable'} · not posted cash.</p>
 <p>{p.fill_count} source executions · {p.settlement_count} settlement occurrences · Native fees {num(p.source_native_fees)} {p.native_currency} · native tax {num(p.source_native_tax)} {p.native_currency}.</p>
 <p>Observed source cash movements {num(p.settled_source_cash_signed)} {p.cash_currency} · explicit cash reversed {num(p.source_cash_reversed)} {p.cash_currency}. Not the current account balance, income, deposited capital or ROI.</p>
 <details><summary className="cursor-pointer font-semibold">Reviewed source occurrences ({p.events.length})</summary>
 {p.events.map(e=><div key={String(e.event_ref)} className="border rounded-lg p-2 mt-2 space-y-1 break-words min-w-0">
 <p>{statusLabel(String(e.type))} · {text(e.event_ref)} · {String(e.economic_date)} · {String(e.observed_at)}</p>
 <p>Source fingerprint {String(e.document_sha).slice(0,12)} · page {String(e.page)}, row {String(e.ordinal)}</p>
 {e.quantity!==undefined&&<p>Source quantity {num(e.quantity)} {e.limit_price!==undefined&&<>· limit {num(e.limit_price)} {p.native_currency}</>}{e.unit_price!==undefined&&<> · executed source price {num(e.unit_price)} {p.native_currency} · gross {num(e.gross)} {p.native_currency}</>}</p>}
 {e.amount!==undefined&&<p>Observed reservation/release {num(e.amount)} {p.cash_currency}; not posted cash.</p>}
 {e.native_net!==undefined&&<p>Settlement {num(e.native_net)} {p.native_currency} · fee {num(e.fee)} · tax {num(e.tax)} · actual source cash {num(e.cash_signed)} {p.cash_currency} · {statusLabel(String(e.fx_state))}{e.fx_rate!==undefined&&<> · source FX {num(e.fx_rate)} {e.fx_residual!==undefined?<> · explicit residual {num(e.fx_residual)} {p.cash_currency}</>:<> · conversion ties without separate residual</>}</>} · {statusLabel(String(e.book_state))}.</p>}
 {e.type==='cash_reversal'&&<p>Actual source cash offset {num(e.cash_signed)} {p.cash_currency}; execution quantity reversal held.</p>}
 </div>)}
 </details>
 <p className="font-medium">Financial posting held · aggregate ROI unavailable. No order submitted and no new trade/cash/holding created.</p>
 {r.review_state==='independently_reviewed_pending_acceptance'&&<button className="btn-primary" type="button" disabled={busy} onClick={()=>void accept(r)}>Accept reviewed source journal</button>}
 </article>})}</section>;
}
