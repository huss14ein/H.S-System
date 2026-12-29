import React, {useContext, useEffect, useRef, useState} from 'react';
import {AuthContext} from '../../context/AuthContext';
import {replayHistoricalAccountSource} from '../../services/reconciliation/historicalAccountSourceReplay';

const shown = (v:string|null) => v === null ? 'Unavailable' : v + ' SAR';

/** No database client: this local diagnostic cannot write or post entries. */
const HistoricalAccountSourceReplayPanel:React.FC = () => {
  const auth=useContext(AuthContext);
  const uid=auth?.user?.id;
  const admin=!!uid&&String(auth?.userRole??'').toLowerCase()==='admin';
  const [report,setReport]=useState<ReturnType<typeof replayHistoricalAccountSource>|null>(null);
  const [error,setError]=useState('');
  const request=useRef(0);
  useEffect(()=>{ request.current++;setReport(null);setError('');return()=>{request.current++;}; },[uid,admin]);
  const load=async(file:File)=>{
    const id=++request.current;
    setReport(null);setError('');
    try {
      if(file.size>1500000)throw Error('Manifest exceeds size limit.');
      const result=replayHistoricalAccountSource(await file.text());
      if(id===request.current)setReport(result);
    }catch(e){ if(id===request.current)setError(e instanceof Error ? e.message : 'Invalid source manifest.'); }
  };
  if(!admin)return null;
  return <details className="rounded-lg border p-3 mt-3">
    <summary className="text-sm font-medium">Historical bank and card source replay</summary>
    <p className="text-xs my-2">Review a sanitized, independently prepared source manifest locally. Source running balances are replayed exactly before considering existing adjustments. This diagnostic does not post, certify, or change financial records. Do not upload bank statements or identifiers.</p>
    <label className="block text-xs">Load source replay JSON manifest<input className="block w-full min-w-0 max-w-full" type="file" accept=".json,application/json" onChange={e=>{const file=e.target.files?.[0];e.target.value='';if(file)void load(file);}}/></label>
    {error&&<p role="alert" className="text-xs text-red-700 mt-2 break-words">{error}</p>}
    {report&&<div className="space-y-2 mt-3 text-xs break-words" aria-label="Source replay result">
      <p className="font-medium">Exact source arithmetic passed: {report.rows.length} rows ({report.from} to {report.through})</p>
      <dl className="grid grid-cols-2 gap-2">
        <dt>Source opening</dt><dd>{shown(report.opening)}</dd>
        <dt>Source credits</dt><dd>{shown(report.credits)}</dd>
        <dt>Source debits</dt><dd>{shown(report.debits)}</dd>
        <dt>Source closing</dt><dd>{shown(report.closing)}</dd>
      </dl>
      <p>Held transfer links: {report.held.count}, gross absolute movement {shown(report.held.absoluteAmount)}. Reported paired links: {report.paired.count}. Neither creates a new movement.</p>
      {!!report.dateAnomalies&&<p className="text-amber-800">{report.dateAnomalies} row(s) have differing source/underlying dates or non-monotonic dates. Source order preserved.</p>}
      <p className="font-medium">Historical adjustments compared, never replayed as source movements</p>
      {report.anchors.length===0?<p>Historical anchor evidence unavailable.</p>:<ul className="space-y-2">{report.anchors.map((a,i)=><li key={i} className="border rounded p-2">
        <p>Observed {a.observedDate}: {shown(a.observedBalance)}. Source cutoff {a.sourceCutoffDate??'Unavailable'}.</p>
        <p>Source balance {shown(a.sourceBalance)} · observed minus source {shown(a.difference)}.</p>
        {a.overlapping&&<p className="text-amber-800">Overlapping or out-of-order source anchor; not a new opening.</p>}
        {a.generatedLink!=='linked'&&<p className="text-amber-800">Generated adjustment link: {a.generatedLink}.</p>}
      </li>)}</ul>}
      <p className="font-medium">Provider mark: {report.mark?.observedDate??'Unavailable'}</p>
      {report.mark&&<dl className="grid grid-cols-2 gap-2">
        <dt>Reported posted balance</dt><dd>{shown(report.mark.postedBalance)}</dd>
        {report.accountKind==='credit'&&<><dt>Reported pending movement</dt><dd>{shown(report.mark.pendingMovement)}</dd><dt>Reported inclusive balance</dt><dd>{shown(report.mark.inclusiveBalance)}</dd></>}
        <dt>Posted minus same-cutoff source</dt><dd>{shown(report.mark.sourceDifference)}</dd>
      </dl>}
      <p className="text-amber-800">Review requires independent evidence for every held link, date ambiguity and provider cutoff. No ledger correction is made here.</p>
      <button type="button" className="btn-outline" onClick={()=>{request.current++;setReport(null);setError('');}}>Clear local review</button>
    </div>}
  </details>;
};
export default HistoricalAccountSourceReplayPanel;
