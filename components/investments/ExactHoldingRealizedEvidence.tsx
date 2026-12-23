import {useEffect,useRef,useState} from 'react';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {supabase} from '../../services/supabaseClient';
import {selectExactHoldingRealizedView} from '../../services/exactHoldingRealizedView';

type Props={portfolioId:string;symbols:readonly string[];ledgerRevision:unknown};
type Rows=ReturnType<typeof selectExactHoldingRealizedView>;
/** The source-verified gross figure is separate from the rounded legacy cache and headline ROI. */
export default function ExactHoldingRealizedEvidence({portfolioId,symbols,ledgerRevision}:Props){
 const {maskBalance}=usePrivacyMask();
 const symbolKey=[...new Set(symbols.map(s=>s.trim().toUpperCase()).filter(Boolean))].sort().join('|');
 const [result,setResult]=useState<{portfolioId:string;symbolKey:string;ledgerRevision:unknown;rows:Rows}|null>(null);
 const [busy,setBusy]=useState(false),[failed,setFailed]=useState(false);
 const generation=useRef(0);
 useEffect(()=>{generation.current++;setResult(null);setBusy(false);setFailed(false);return()=>{generation.current++;};},[portfolioId,symbolKey,ledgerRevision]);
 const current=result&&result.portfolioId===portfolioId&&result.symbolKey===symbolKey&&result.ledgerRevision===ledgerRevision?result:null;
 const load=async()=>{
  if(!supabase||busy||!symbolKey)return;
  const request=++generation.current;setBusy(true);setFailed(false);setResult(null);
  try {
   const {data,error}=await supabase.rpc('read_exact_execution_evidence_scope',{p_portfolio:portfolioId});
   if(error)throw new Error('Exact source evidence unavailable.');
   const rows=selectExactHoldingRealizedView(data,portfolioId,symbolKey.split('|'));
   if(request===generation.current)setResult({portfolioId,symbolKey,ledgerRevision,rows});
  } catch {if(request===generation.current)setFailed(true);}
  finally {if(request===generation.current)setBusy(false);}
 };
 if(!symbolKey)return null;
 return <div className="rounded-lg border border-slate-200 p-3 text-sm space-y-2" aria-label="Verified gross realized holding evidence">
  <p className="text-xs text-slate-600">Exact source-price FIFO gross realized P/L; separate from broker settlement, net realized return and portfolio ROI.</p>
  <button type="button" className="btn-secondary" disabled={busy||!supabase} onClick={()=>void load()}>{busy?'Checking verified source…':'Read exact gross realized P/L'}</button>
  {failed&&<p role="status">Verified gross realized P/L unavailable. Rounded legacy values are not substituted.</p>}
  {current&&<ul className="space-y-1">{current.rows.map(row=><li key={row.symbol} className="flex flex-wrap gap-2 justify-between">
   <span>{row.symbol}</span>{row.status==='verified_gross_basis'?<span className="tabular-nums" title={maskBalance('Exact USD '+row.exactGrossUsd.numerator+'/'+row.exactGrossUsd.denominator)}>{maskBalance('USD '+row.displayGrossUsd)}</span>:<span>Unavailable</span>}
  </li>)}</ul>}
 </div>;
}
