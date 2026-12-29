import RecoveredCorporateSnapshotProofPanel from './RecoveredCorporateSnapshotProofPanel';
import {useState} from 'react';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {supabase} from '../../services/supabaseClient';
import {exactGrossFormat,verifyRecoveredSourceGross} from '../../services/recoveredSourceGross';
export default function RecoveredSourceGrossPanel({portfolios}:{portfolios:{id:string;name:string}[]}){
 const {maskBalance}=usePrivacyMask();const [selected,setSelected]=useState(''),[result,setResult]=useState<ReturnType<typeof verifyRecoveredSourceGross>>(null),[status,setStatus]=useState(''),[busy,setBusy]=useState(false);
 const read=async()=>{if(!supabase||!selected||busy)return;setBusy(true);setResult(null);setStatus('');
  try{const {data,error}=await supabase.rpc('read_recovered_source_gross',{p_portfolio:selected});if(error)throw Error('Source not available');
   if(data?.status==='not_reviewed'){setStatus('No activated complete source gross review.');return;}const r=verifyRecoveredSourceGross(data,selected);if(!r)throw Error('Source exact replay unavailable');setResult(r);
  }catch{setStatus('Complete gross source review unavailable or stale; no unsupported figures shown.');}finally{setBusy(false);}
 };
 return <section aria-label="Complete recovered gross source history" className="border rounded p-3 space-y-2 min-w-0 text-sm">
  <h3 className="font-semibold">Complete gross source history</h3>
  <p className="text-xs">Independently verified complete statement gross FIFO; different execution currencies stay separate. Does not restore the legacy canonical ledger or establish net fees/portfolio ROI.</p>
  <label className="block">Portfolio<select disabled={busy} value={selected} onChange={e=>{setSelected(e.target.value);setResult(null);setStatus('');}} className="w-full border rounded p-2"><option value="">Choose portfolio</option>{portfolios.map(p=><option value={p.id} key={p.id}>{p.name}</option>)}</select></label>
  <button type="button" disabled={busy||!selected||!supabase} onClick={()=>void read()}>Read complete recovered gross history</button>
  {status&&<p role="status" className="text-xs">{status}</p>}
  {result&&<div className="space-y-2 text-xs break-words">
   <p>{result.historical_symbol_count} of {result.historical_symbol_count} historical symbols verified ({result.usd_symbols} USD; {result.native_sar_symbols} native SAR), {result.current_position_count} open positions.</p>
   <p>{result.trade_count} original trades + {result.reversal_count} explicit cash-only reversal, {result.distinct_source_claims} distinct source claims and {result.prior_canonical_reference_count} prior crosswalk references.</p>
   <p className="font-semibold">Exact gross FIFO: {maskBalance(exactGrossFormat(result.gross_usd)+' USD')}; {maskBalance(exactGrossFormat(result.gross_native_sar)+' SAR')}.</p>
   <p>Exact open FIFO basis: {maskBalance(exactGrossFormat(result.open_fifo_basis_usd)+' USD')}; {maskBalance(exactGrossFormat(result.open_fifo_basis_native_sar)+' SAR')}.</p>
   <p>Source through {result.source_through}. Separate source-only result; no ledger mutation or mixed-currency total. Net fee attribution and total ROI are distinct.</p>
   <RecoveredCorporateSnapshotProofPanel key={selected} portfolio={selected}/>
   {result.rows.map(r=><details className="border rounded p-2" key={r.symbol}><summary>{r.symbol}: {maskBalance(exactGrossFormat(r.gross)+' '+r.currency)}</summary><p>Quantity: {maskBalance(exactGrossFormat(r.quantity))}; open FIFO basis {maskBalance(exactGrossFormat(r.basis)+' '+r.currency)}; {r.executions.length} source trades.</p></details>)}
  </div>}
 </section>;
}
