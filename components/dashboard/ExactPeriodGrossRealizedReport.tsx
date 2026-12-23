import {useRef,useState} from 'react';
import {supabase} from '../../services/supabaseClient';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {exactPeriodGrossRealized} from '../../services/exactPeriodGrossRealized';
import type {ExactAuditedScope} from '../../services/exactVerifiedRealizedProjection';

type Result=ReturnType<typeof exactPeriodGrossRealized>;
/** Explicit report request; no real data is cached or persisted by this component. */
export default function ExactPeriodGrossRealizedReport({portfolios}:{portfolios:{id:string;name:string}[]}){
 const {maskBalance}=usePrivacyMask();
 const [selected,setSelected]=useState(''),[start,setStart]=useState(''),[end,setEnd]=useState('');
 const [result,setResult]=useState<Result|null>(null),[busy,setBusy]=useState(false),[error,setError]=useState('');
 const request=useRef(0);
 const reset=()=>{request.current++;setResult(null);setError('');setBusy(false);};
 const load=async()=>{
  if(!supabase||busy||!portfolios.some(p=>p.id===selected)||!start||!end||start>end)return;
  const token=++request.current;setBusy(true);setResult(null);setError('');
  try{
   const {data,error}=await supabase.rpc('read_exact_execution_evidence_scope',{p_portfolio:selected});
   if(error||!data||data.portfolioId!==selected||!Array.isArray(data.symbols))throw Error('Unavailable exact source');
   const next=exactPeriodGrossRealized(data as ExactAuditedScope,start,end);
   if(request.current===token)setResult(next);
  }catch{if(request.current===token)setError('Exact verified history unavailable. No legacy amounts substituted.');}finally{if(request.current===token)setBusy(false);}
 };
 const visible=result&&result.portfolioId===selected&&result.start===start&&result.end===end&&portfolios.some(p=>p.id===selected);
 return <section aria-label="Exact period gross realized P/L" className="border rounded-xl p-3 min-w-0 space-y-2 text-sm bg-white">
  <h4 className="font-semibold">Verified gross realized P/L by period (USD)</h4>
  <p className="text-xs text-slate-600">Source execution-price FIFO, before fees or actual FX. Only independently verified returned symbols count. No estimate or portfolio ROI is derived. The source read does not establish a complete statement cutoff for the requested dates.</p>
  <label className="block">Portfolio<select className="w-full border rounded p-2" value={selected} onChange={e=>{reset();setSelected(e.target.value);}}><option value="">Choose portfolio</option>{portfolios.map(p=><option key={p.id} value={p.id}>{p.name}</option>)}</select></label>
  <div className="grid grid-cols-1 sm:grid-cols-2 gap-2">
   <label>From (inclusive)<input className="w-full border rounded p-2" type="date" value={start} onChange={e=>{reset();setStart(e.target.value);}}/></label>
   <label>To (inclusive)<input className="w-full border rounded p-2" type="date" value={end} onChange={e=>{reset();setEnd(e.target.value);}}/></label>
  </div>
  <button type="button" className="btn-secondary" disabled={!supabase||busy||!selected||!start||!end||start>end} onClick={()=>void load()}>{busy?'Reading verified source…':'Read exact period report'}</button>
  {error&&<p role="status">{error}</p>}
  {visible&&<>
   <p className="text-xs">Coverage: {result.verifiedCount} of {result.totalSymbols} returned symbols. {result.coverage==='complete_returned_scope'?'All returned symbol gross histories verified; statement interval completeness and whole-portfolio net return are unavailable.':result.coverage==='partial'?'Partial verified subtotal only. Full result unavailable.':'Gross result unavailable.'}</p>
   {result.grossVerifiedSubtotalDisplayUsd!==null&&<><p className="font-semibold tabular-nums">Verified gross subtotal: {maskBalance('USD '+result.grossVerifiedSubtotalDisplayUsd)}</p><p className="text-xs break-all">Exact fraction (USD): {maskBalance(result.grossVerifiedSubtotalUsd!.numerator+'/'+result.grossVerifiedSubtotalUsd!.denominator)}. Display rounded only at cents.</p></>}
   {result.saleCount===0&&<p className="text-xs">No verified sales in the returned evidence for this window. Actual period realized P/L is unavailable.</p>}
   <p className="text-xs">Net realized: unavailable. Not portfolio ROI. Refresh to re-read current verified evidence.</p>
   <ul>{result.rows.map(row=><li className="break-words" key={row.symbol}>{row.symbol}: {row.status==='unavailable'?'Unavailable':row.displayUsd===null?'No verified sales in window':maskBalance('USD '+row.displayUsd)+' ('+row.saleCount+' verified sales)'}</li>)}</ul>
  </>}
 </section>;
}
