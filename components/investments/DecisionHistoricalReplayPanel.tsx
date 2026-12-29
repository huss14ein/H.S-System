import {useState} from 'react';
import {supabase} from '../../services/supabaseClient';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {parseDecisionReplays,replayHistoricalDecision,type ReplaySource} from '../../services/decisionHistoricalReplay';
import type {DecisionSource,HypotheticalBand,HypotheticalLimits} from '../../services/buySellDecisionSimulator';
export default function DecisionHistoricalReplayPanel({source,bands,limits}:{source:DecisionSource;bands:HypotheticalBand[];limits:HypotheticalLimits}){
 const [rows,setRows]=useState<ReplaySource[]|null>(null),[selected,setSelected]=useState(''),[status,setStatus]=useState('');
 const {maskSensitive,maskBalance}=usePrivacyMask();
 const load=async()=>{setStatus('');try{const r=await supabase?.rpc('read_my_finova_decision_replays'),p=r&&!r.error?parseDecisionReplays(r.data):null;if(!p)throw Error();setRows(p.filter(x=>x.source_id===source.id));setSelected('');}catch{setRows(null);setSelected('');setStatus('Independently reviewed historical series unavailable. Replay held.')}};
 const selectedRow=rows?.find(r=>r.id===selected)??null,result=replayHistoricalDecision(source,selectedRow,bands,limits);
 return <section aria-label="Historical decision replay" className="border rounded-lg p-3 min-w-0 space-y-2 break-words">
 <h4 className="font-semibold">Historical decision replay (theoretical only)</h4>
 <p>Uses enabled bands above in listed order. Enter quantity and range; ignores assumed staged execution and charge inputs here, using each independently reviewed next sample price and native fees/tax. No fills inferred between observations. Complete opening cash, lots, ordered source samples and corporate-action coverage required. Series with corporate actions or gaps are held until supported; no real performance or guarantee.</p>
 <button type="button" className="btn-outline" onClick={()=>void load()}>Read reviewed historical series</button>{status&&<p role="status">{status}</p>}{rows?.length===0&&<p>No reviewed complete series for this position. Replay held.</p>}
 {!!rows?.length&&<label className="block">Historical source series<select className="select-base w-full" value={selected} onChange={e=>setSelected(e.target.value)}><option value="">Choose reviewed series</option>{rows.map(r=><option key={r.id} value={r.id}>{r.manifest.opening_at} to {r.manifest.end_at}</option>)}</select></label>}
 {selectedRow&&<><p role="status">{result.reason}</p>{result.state==='theoretical'&&<><p>Opening marked equity {maskBalance(result.openingEquity)} · ending marked equity {maskBalance(result.endingEquity)} {source.manifest.currency} · theoretical change {maskBalance(result.change)} · theoretical return {maskBalance(result.returnPct)}%.</p>
 {maskSensitive?<p>Historical monetary detail hidden by privacy mask.</p>:<div className="overflow-x-auto max-w-full" tabIndex={0} role="region" aria-label="Theoretical historical replay rows"><table className="w-full text-left"><thead><tr>{['Timestamp','Action','Quantity','Basis','Cash','Marked equity','SAR reference','Cumulative FIFO P/L'].map(h=><th scope="col" key={h} className="p-2">{h}</th>)}</tr></thead><tbody>{result.rows.map(r=><tr key={r.at}>{[r.at,r.action,r.quantity,r.basis,r.cash,r.markedEquity,r.referenceSar,r.fifoPnl].map((v,i)=><td className="p-2" key={i}>{v}</td>)}</tr>)}</tbody></table></div>}</>}</>}
 </section>
}
