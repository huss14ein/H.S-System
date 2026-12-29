import {useState} from 'react';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {supabase} from '../../services/supabaseClient';
type Result={status:'verified_canonical_economic_disposition';source_id:string;symbol:string;pre_split_quantity:string;derived_post_split_quantity:string;raw_sale_quantity:string;raw_reversal_quantity:'not_quoted';raw_reversal_cash_sar:string;economic_sale_cash_sar:string;gross_realized_usd:string;open_basis_before_disposition_usd:string;final_quantity:'0';native_source_cash_sar:string;source_vs_reference_unclassified_sar:string;raw_trade_count:number;raw_reversal_count:number;legacy_unmatched_count:number;cash_posted:false;ledger_mutated:false;actual_ledger_closed:false;net_realized:'unavailable';roi:'unavailable';action:{numerator:string;denominator:string;adjusted_trading_date:string;issuer_url:string;exchange_url:string}};
const dec=(x:unknown)=>typeof x==='string'&&/^-?\d+(\.\d+)?$/.test(x);
const isResult=(x:unknown):x is Result=>{
 const r=x as Result;
 return !!r&&r.status==='verified_canonical_economic_disposition'&&!!r.source_id&&!!r.symbol&&r.raw_reversal_quantity==='not_quoted'&&r.final_quantity==='0'&&r.cash_posted===false&&r.ledger_mutated===false&&r.actual_ledger_closed===false&&r.net_realized==='unavailable'&&r.roi==='unavailable'&&Number.isSafeInteger(r.raw_trade_count)&&r.raw_trade_count>0&&r.raw_reversal_count===1&&Number.isSafeInteger(r.legacy_unmatched_count)&&r.legacy_unmatched_count>=0&&[r.pre_split_quantity,r.derived_post_split_quantity,r.raw_sale_quantity,r.raw_reversal_cash_sar,r.economic_sale_cash_sar,r.gross_realized_usd,r.open_basis_before_disposition_usd,r.native_source_cash_sar,r.source_vs_reference_unclassified_sar,r.action?.numerator,r.action?.denominator].every(dec);
};
export default function ExactCorporateReversalDispositionPanel(){
 const {maskBalance}=usePrivacyMask();
 const [rows,setRows]=useState<Result[]>([]),[status,setStatus]=useState(''),[busy,setBusy]=useState(false);
 const read=async()=>{if(!supabase||busy)return;setBusy(true);setRows([]);setStatus('');
  try{const {data,error}=await supabase.rpc('read_exact_corporate_reversal_dispositions');if(error||!Array.isArray(data)||!data.every((r:any)=>isResult(r)||r?.status==='stale_review_required'))throw Error('Canonical source unavailable');
   setRows(data.filter(isResult));if(data.some((r:any)=>r.status==='stale_review_required'))setStatus('A source disposition review is stale; no unsupported figures shown.');else if(data.length===0)setStatus('No active canonical source disposition review.');
  }catch{setStatus('Exact source disposition unavailable; no values inferred.');}finally{setBusy(false);}
 };
 return <section aria-label="Verified corporate economic disposition" className="border rounded p-3 text-sm space-y-2 min-w-0">
  <h4 className="font-semibold">Verified corporate economic disposition</h4>
  <button type="button" disabled={busy||!supabase} onClick={()=>void read()}>Read verified corporate disposition</button>
  {status&&<p role="status" className="text-xs">{status}</p>}
  {rows.map(r=><div key={r.source_id} className="space-y-1 break-words text-xs">
   <p className="font-semibold">{r.symbol}: final quantity {r.final_quantity}</p>
   <p>Primary reverse split {r.action.numerator}:{r.action.denominator}, effective {r.action.adjusted_trading_date}; pre-split inventory {maskBalance(r.pre_split_quantity)}. Derived economic disposition {maskBalance(r.derived_post_split_quantity)} shares.</p>
   <p>Raw source sale quantity {maskBalance(r.raw_sale_quantity)} is preserved; explicit reversal cash {maskBalance(r.raw_reversal_cash_sar+' SAR')}. The reversal source did not quote quantity.</p>
   <p>Exact source-derived gross FIFO P/L {maskBalance(r.gross_realized_usd+' USD')}; prior open gross basis {maskBalance(r.open_basis_before_disposition_usd+' USD')}.</p>
   <p>Economic sale cash {maskBalance(r.economic_sale_cash_sar+' SAR')}; lifetime native source cash {maskBalance(r.native_source_cash_sar+' SAR')}. Reference difference {maskBalance(r.source_vs_reference_unclassified_sar+' SAR')} remains unclassified.</p>
   <p>{r.raw_trade_count} raw source trades and {r.raw_reversal_count} explicit reversal; {r.legacy_unmatched_count} unsupported book rows preserved and excluded. Gross only; net fee attribution and ROI are separate. No cash posting or ledger mutation.</p>
  </div>)}
 </section>;
}
