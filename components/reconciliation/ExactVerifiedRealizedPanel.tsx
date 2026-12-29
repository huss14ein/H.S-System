import RecoveredSourceGrossPanel from './RecoveredSourceGrossPanel';
import {useState} from 'react';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {supabase} from '../../services/supabaseClient';
import {buildExactVerifiedRealizedProjection,type ExactAuditedScope} from '../../services/exactVerifiedRealizedProjection';

type Projection=ReturnType<typeof buildExactVerifiedRealizedProjection>;
type Props={portfolios:{id:string;name:string}[]};
/** Read-only scoped gross FIFO audit, deliberately separate from current total ROI. */
export default function ExactVerifiedRealizedPanel({portfolios}:Props){
 const {maskBalance}=usePrivacyMask();
 const [selected,setSelected]=useState(''),[result,setResult]=useState<Projection|null>(null),[status,setStatus]=useState(''),[busy,setBusy]=useState(false);
 const load=async()=>{
  if(!supabase||!selected||busy)return;setBusy(true);setResult(null);setStatus('');
  try{
   const {data,error}=await supabase.rpc('read_exact_execution_evidence_scope',{p_portfolio:selected});
   if(error||!data||data.portfolioId!==selected||!Array.isArray(data.symbols))throw Error('Exact verified history is unavailable.');
   setResult(buildExactVerifiedRealizedProjection(data as ExactAuditedScope));
  }catch{setStatus('Exact verified history unavailable. No legacy rounded values substituted.');}finally{setBusy(false);}
 };
 return <section aria-label="Independently verified gross realized audit" className="border rounded-lg p-3 min-w-0 space-y-2 text-sm">
  <h3 className="font-semibold">Exact verified gross realized P/L</h3>
  <p className="text-xs text-slate-600">Ordinary verified USD trades only. Source price basis and broker-reported SAR cash are separate. This is not net realized return or portfolio ROI.</p>
  <label className="block">Portfolio<select value={selected} disabled={busy} onChange={e=>{setSelected(e.target.value);setResult(null);setStatus('');}} className="w-full border rounded p-2"><option value="">Choose portfolio</option>{portfolios.map(p=><option key={p.id} value={p.id}>{p.name}</option>)}</select></label>
  <button type="button" className="btn-secondary" disabled={!selected||busy||!supabase} onClick={()=>void load()}>Read exact verified history</button>
  <RecoveredSourceGrossPanel portfolios={portfolios}/>
  {status&&<p role="status">{status}</p>}
  {result&&<>
   <p className="text-xs">Verified gross scope: {result.verifiedCount} of {result.totalSymbols} symbols. {result.completeGrossScope?'All ordinary symbols in this scope verified.':'Full portfolio gross result unavailable.'}</p>
   {result.verifiedGrossSubtotalDisplayUsd!==null&&<p className="font-semibold tabular-nums">Verified gross subtotal: {maskBalance('USD '+result.verifiedGrossSubtotalDisplayUsd)}</p>}
   <p className="text-xs">Net realized: unavailable. Display rounded to cents only after exact calculation.</p>
   {result.rows.map(row=><details key={row.symbol} className="border rounded p-2"><summary>{row.symbol}: {row.status==='verified_gross_basis'?maskBalance('USD '+row.grossFifoDisplayUsd):row.nativeSarSource?maskBalance('SAR '+row.nativeSarSource.grossFifoSar)+' (source only)':'Unavailable'}</summary>
    {row.status==='incomplete'?<p className="text-xs">{row.reason}</p>:<>
      <p className="text-xs break-all">Exact gross FIFO (USD): {maskBalance(row.grossFifoUsd.numerator+'/'+row.grossFifoUsd.denominator)}</p>
      <p className="text-xs break-all">Exact open weighted-average basis (USD/unit): {maskBalance(row.openWacAverageUsd.numerator+'/'+row.openWacAverageUsd.denominator)}</p>
      {row.exactBasisSource==='verified_split_adjusted_source_facts'&&<p className="text-xs">Verified original execution fields and split-normalized FIFO lots. No split reapplied; exact rational WAC is authoritative{row.numericAverageCacheAuthoritative===false?' (legacy finite average cache is not authoritative)':''}. Source gross only, not net realized or ROI.</p>}
      {row.sourceDifferences.length>0&&<p className="text-xs">Source vs reference cash differences remain unclassified. No fee or FX assumed: {row.sourceDifferences.length} execution(s).</p>}
    </>}
    {row.equivalentGroupSource&&<div className="text-xs space-y-1 break-all">
     <p>Equivalent group: source executions and legacy identities proven as sets, not individually paired. No ledger changed.</p>
     {row.status==='incomplete'&&<p>Source-only gross FIFO (USD): {maskBalance(row.equivalentGroupSource.fifoGross)}. Legacy fields differ; not included in verified gross subtotal.</p>}
     {row.status==='incomplete'&&<p>Source exact weighted average (USD/unit): {maskBalance(row.equivalentGroupSource.wacAverage.numerator+'/'+row.equivalentGroupSource.wacAverage.denominator)}</p>}
     <p>Source-reported signed cash (SAR): {maskBalance(row.equivalentGroupSource.settlementSar)}; unclassified difference (SAR): {maskBalance(row.equivalentGroupSource.unclassifiedSar)}.</p>
    </div>}
    {row.nativeSarSource&&<div className="text-xs space-y-1 break-all">
      <p>Native Saudi source evidence. Separate SAR result; not included in USD subtotal. Legacy USD fields unchanged.</p>
      <p>Exact gross FIFO (SAR): {maskBalance(row.nativeSarSource.grossFifoSar)}</p>
      <p>Source weighted-average cost (SAR/unit): {maskBalance(row.nativeSarSource.wacAverageSar.numerator+'/'+row.nativeSarSource.wacAverageSar.denominator)}</p>
      <p>Source-reported signed cash (SAR): {maskBalance(row.nativeSarSource.sourceCashSar)}; unclassified difference (SAR): {maskBalance(row.nativeSarSource.unclassifiedSar)}.</p>
    </div>}
   </details>)}
  </>}
 </section>;
}
