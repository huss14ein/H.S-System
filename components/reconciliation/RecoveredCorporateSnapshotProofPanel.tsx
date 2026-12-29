import {useState} from 'react';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {supabase} from '../../services/supabaseClient';
import {exactGrossFormat} from '../../services/recoveredSourceGross';
type Q={n:string;d:string};
type Row={symbol:string;kind:'prior_split_ledger_correction'|'prior_ordinary_lot_correction'|'verified_source_only_corporate_disposition';quantity:Q;fifo_basis:Q;gross_fifo:Q;wac_basis?:Q;wac_average?:Q;legacy_average_display?:string;numeric_average_authoritative?:boolean;source_trade_count:number;canonical_lot_count?:number;canonical_action_count?:number;canonical_snapshot_exact:boolean;action_reapplied:false;action?:{numerator:string;denominator:string;adjusted_trading_date:string};derived_disposition_quantity?:string;raw_reversal_quantity?:'not_quoted'};
type Proof={status:'verified_current_corporate_source_and_prior_lot_proof';portfolio_id:string;rows:Row[];split_count:number;ordinary_count:number;source_disposition_count:number;ledger_mutated:false;action_reapplied:false;net_realized:'unavailable';roi:'unavailable'};
function valid(v:unknown,p:string):v is Proof{
 try{const r=v as Proof;if(r.status!=='verified_current_corporate_source_and_prior_lot_proof'||r.portfolio_id!==p||r.ledger_mutated!==false||r.action_reapplied!==false||r.net_realized!=='unavailable'||r.roi!=='unavailable'||!Array.isArray(r.rows)||r.rows.length!==r.split_count+r.ordinary_count+r.source_disposition_count)return false;
 const ids=new Set<string>();let split=0,ordinary=0,disp=0;
 for(const x of r.rows){if(!/^[A-Z0-9.\-]{1,20}$/.test(x.symbol)||ids.has(x.symbol)||x.action_reapplied!==false||!Number.isSafeInteger(x.source_trade_count)||x.source_trade_count<=0)return false;ids.add(x.symbol);for(const q of [x.quantity,x.fifo_basis,x.gross_fifo])exactGrossFormat(q);
  if(x.kind==='verified_source_only_corporate_disposition'){disp++;if(x.canonical_snapshot_exact!==false||exactGrossFormat(x.quantity)!=='0'||exactGrossFormat(x.fifo_basis)!=='0'||x.raw_reversal_quantity!=='not_quoted'||!x.derived_disposition_quantity)return false;}
  else {if(x.canonical_snapshot_exact!==true||typeof x.numeric_average_authoritative!=='boolean'||!x.wac_average||!x.wac_basis||!Number.isSafeInteger(x.canonical_lot_count)||!Number.isSafeInteger(x.canonical_action_count))return false;exactGrossFormat(x.wac_average);exactGrossFormat(x.wac_basis);if(x.kind==='prior_split_ledger_correction'){split++;if(!x.action?.numerator||!x.action.denominator||!x.action.adjusted_trading_date)return false;}else if(x.kind==='prior_ordinary_lot_correction')ordinary++;else return false;}
 }
 return split===r.split_count&&ordinary===r.ordinary_count&&disp===r.source_disposition_count;
 }catch{return false;}
}
export default function RecoveredCorporateSnapshotProofPanel({portfolio}:{portfolio:string}){
 const {maskBalance}=usePrivacyMask();const [result,setResult]=useState<Proof|null>(null),[status,setStatus]=useState(''),[busy,setBusy]=useState(false);
 const read=async()=>{if(!supabase||busy||!portfolio)return;setBusy(true);setResult(null);setStatus('');try{const {data,error}=await supabase.rpc('read_recovered_corporate_snapshot_proof',{p_portfolio:portfolio});if(error||!valid(data,portfolio))throw Error('Stale source proof');setResult(data);}catch{setStatus('Corporate action or prior lot proof unavailable/stale; no action reapplied.');}finally{setBusy(false);}};
 const f=(x:Q)=>maskBalance(exactGrossFormat(x));
 return <section aria-label="Verified corporate action and prior lot proof" className="border rounded p-2 text-xs space-y-2 min-w-0">
  <h4 className="font-semibold">Corporate actions and prior lot corrections</h4><button type="button" disabled={!portfolio||busy||!supabase} onClick={()=>void read()}>Read verified corporate and prior lot proof</button>
  {status&&<p role="status">{status}</p>}
  {result&&<><p>{result.split_count} unchanged canonical split corrections; {result.ordinary_count} unchanged prior ordinary lot correction(s); {result.source_disposition_count} verified source-only corporate disposition. No action reapplied, no ledger mutation.</p>
   {result.rows.map(x=><div className="border rounded p-2 break-words" key={x.symbol}><p className="font-semibold">{x.symbol}: exact quantity {f(x.quantity)}</p>
    {x.action&&<p>Primary ratio {x.action.numerator}:{x.action.denominator}, adjusted trading date {x.action.adjusted_trading_date}.</p>}
    <p>Open FIFO basis {f(x.fifo_basis)} USD; gross FIFO P/L {f(x.gross_fifo)} USD.</p>
    {x.wac_average&&x.wac_basis&&<><p>Exact WAC {f(x.wac_average)} USD/unit; weighted-average basis {f(x.wac_basis)} USD.</p>{x.numeric_average_authoritative===false&&<p>Legacy display {maskBalance(x.legacy_average_display??'')} USD is not the exact rational authority.</p>}<p>{x.canonical_lot_count} original lots and {x.canonical_action_count} applied action record(s); prior snapshot exact and unchanged.</p></>}
    {x.kind==='verified_source_only_corporate_disposition'&&<p>Derived economic disposition {maskBalance(x.derived_disposition_quantity??'')} shares; raw reversal quantity not quoted. Source-only, not a legacy ledger closure.</p>}
   </div>)}<p>Exact gross/WAC proof only. Net fees and overall ROI are separate.</p></>}
 </section>;
}
