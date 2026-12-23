import {useContext,useState} from 'react';
import {AuthContext} from '../../context/AuthContext';
import {DataContext} from '../../context/DataContext';
import {supabase} from '../../services/supabaseClient';
import {useConfirmAction} from '../../hooks/useConfirmAction';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {parseExactExecutionEvidencePlan,type ExactEvidencePlan} from '../../services/exactExecutionEvidencePlan';
import {formatUnknownError} from '../../utils/formatUnknownError';
type Preview={id:string;symbol:string;row_count:number;quantity:string;fifo_realized_exact_usd:string;source_difference_count:number;unclassified_difference_sar:string};
export default function ExactExecutionEvidenceCommitPanel(){
 const auth=useContext(AuthContext),ctx=useContext(DataContext),confirm=useConfirmAction(),{maskBalance}=usePrivacyMask();
 const admin=String(auth?.userRole??'').toLowerCase()==='admin'&&!!auth?.user?.id;
 const [plans,setPlans]=useState<ExactEvidencePlan[]>([]),[preview,setPreview]=useState<Preview[]>([]),[checked,setChecked]=useState(false),[busy,setBusy]=useState(false),[status,setStatus]=useState('');
 const load=async(f:File)=>{setPlans([]);setPreview([]);setChecked(false);setStatus('');setBusy(true);try{if(f.size>2000000)throw Error('Plan too large.');setPlans(parseExactExecutionEvidencePlan(await f.text()));}catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}};
 const review=async()=>{if(!admin||!supabase||busy||!checked||!plans.length)return;setBusy(true);setPreview([]);setStatus('');try{
  const {data,error}=await supabase.rpc('preview_commit_exact_execution_evidence_batch',{p_plans:plans});
  if(error)throw error;if(data?.ok!==true||data?.source_evidence_only!==true||data?.ledger_mutated!==false||data?.rows!==plans.length||!Array.isArray(data.results)||data.results.length!==plans.length||plans.some(p=>!data.results.some((x:Preview)=>x.id===p.id&&x.symbol===p.symbol&&x.row_count===p.events.length)))throw Error('Exact read-only preview not verified.');
  setPreview(data.results);setStatus('Exact current ledger matches source evidence. No data changed.');
 }catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}};
 const apply=async()=>{if(!admin||!supabase||busy||!checked||!preview.length||preview.length!==plans.length)return;setBusy(true);try{
  if(!await confirm({title:'Commit exact source evidence only?',message:'Existing trades, current balances, capital, holdings and lot lineage remain unchanged. Source-reference settlement differences are not fees or net realized. A mismatched row aborts the batch.',details:preview.map(x=>x.symbol+': '+x.row_count+' matched executions'),confirmLabel:'Commit exact source evidence'}))return;
  const {data,error}=await supabase.rpc('commit_exact_execution_evidence_batch',{p_plans:plans});if(error)throw error;
  if(data?.ok!==true||data?.rows!==plans.length||data?.source_evidence_only!==true||data?.ledger_mutated!==false)throw Error('Commit response not verified. Keep the same plan and review before retrying.');
  setStatus('Exact source evidence committed. Existing financial rows unchanged. Read the exact gross report again.');setPlans([]);setPreview([]);setChecked(false);
  try{await ctx?.refreshData();}catch{setStatus('Exact source evidence committed. Refresh the report to read updated coverage.');}
 }catch(e){setStatus(formatUnknownError(e));}finally{setBusy(false);}};
 if(!admin)return null;
 return <details className="border rounded p-3 mt-2"><summary className="text-sm font-medium">Commit aligned exact source evidence</summary><p className="text-xs">Only independently reviewed execution facts already matching the ledger. No financial-row edits, no raw statement upload. The exact gross reader uses the facts; unverified net and settlement differences stay separate.</p>
 <label className="text-xs block">Load reviewed source-only JSON plan<input type="file" accept=".json,application/json" disabled={busy} onChange={e=>{const f=e.target.files?.[0];e.target.value='';if(f)void load(f);}}/></label>
 {plans.length>0&&<div className="text-xs"><p>{plans.length} symbols · {plans.reduce((n,p)=>n+p.events.length,0)} executions · cash remains {maskBalance(plans[0].expected_cash+' SAR')}</p>
 <label className="block"><input type="checkbox" checked={checked} disabled={busy} onChange={e=>{setChecked(e.target.checked);setPreview([]);}}/> I verified source facts, current ledger and private backup.</label>
 <button type="button" className="btn-secondary" disabled={!checked||busy||!!preview.length} onClick={()=>void review()}>Preview aligned exact evidence</button>
 {preview.length>0&&<><ul>{preview.map(x=><li key={x.id}>{x.symbol}: {x.row_count} executions · exact gross FIFO {maskBalance(x.fifo_realized_exact_usd+' USD')}{x.source_difference_count?' · separate unclassified SAR settlement difference':''}</li>)}</ul><button type="button" className="btn-primary" disabled={busy||!checked} onClick={()=>void apply()}>Commit reviewed source-only evidence</button></>}
 </div>}{status&&<p role="status" className="text-xs">{status}</p>}</details>;
}
