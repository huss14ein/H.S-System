import React,{useState} from 'react';
import {buildVerifiedSourceCashReport,type SourceCashReport} from '../../services/reconciliation/verifiedSourceCashReport';
import {formatUnknownError} from '../../utils/formatUnknownError';
/** Local reviewed evidence only. No API, settings acknowledgement, ledger write or warning override. */
const VerifiedSourceCashReportPanel:React.FC=()=>{
 const [report,setReport]=useState<SourceCashReport|null>(null),[digest,setDigest]=useState(''),[error,setError]=useState('');
 const load=async(file:File)=>{setReport(null);setError('');setDigest('');if(file.size>2000000){setError('Reviewed cash report is too large.');return;}try{const raw=await file.text(),r=buildVerifiedSourceCashReport(raw);const b=await crypto.subtle.digest('SHA-256',new TextEncoder().encode(raw));setDigest(Array.from(new Uint8Array(b)).map(x=>x.toString(16).padStart(2,'0')).join(''));setReport(r);}catch(e){setError(formatUnknownError(e));}};
 return <details className="border rounded p-3 mt-3"><summary className="text-sm font-medium">Verified source cash report (read only)</summary>
  <p className="text-xs my-2">Locally review independently verified statement postings and later confirmed notices. No economic transaction, budget or existing cash warning is modified.</p>
  <label className="block text-xs">Review source cash evidence JSON<input type="file" accept=".json,application/json" onChange={e=>{const f=e.target.files?.[0];e.target.value='';if(f)void load(f);}}/></label>
  {report&&<div className="text-xs space-y-1 mt-2" role="status">
   <p>Account reference …{report.accountId.slice(-8)} · as of {report.asOfDate}</p><p>Independent statement opening: {report.openingSar} SAR (not income)</p><p>{report.sourceRows} statement postings through {report.cutoff}: {report.statementClosingSar} SAR</p>
   <p>{report.laterRows} later confirmed notices: {report.laterNetSar} SAR</p><p>Derived cash: {report.derivedCurrentSar} SAR</p><p>Supplied verified current anchor: {report.verifiedAnchorSar} SAR · Difference: {report.driftSar} SAR</p>
   <p>{report.cashMatches?'Source cash comparison matches.':'Source cash does not match the supplied anchor.'} Economic mapping remains unresolved: {report.unresolvedSource} source / {report.unresolvedLegacy} legacy rows.</p>
   <p>Existing ledger warning unchanged. Review fingerprint: {digest}</p>
  </div>}
  {error&&<p className="text-xs text-red-700" role="alert">{error}</p>}
 </details>;
};
export default VerifiedSourceCashReportPanel;
