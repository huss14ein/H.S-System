import {useContext,useEffect,useRef,useState} from 'react';
import {AuthContext} from '../../context/AuthContext';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {DataContext} from '../../context/DataContext';
import {supabase} from '../../services/supabaseClient';
import {isPersonalWealth} from '../../utils/wealthScope';
import {useConfirmAction} from '../../hooks/useConfirmAction';
import {formatUnknownError} from '../../utils/formatUnknownError';
import {parseVerifiedBrokerMarkOnly,type VerifiedBrokerMarkOnlyPlan} from '../../services/verifiedBrokerMarkOnly';
type MarkRead=Pick<VerifiedBrokerMarkOnlyPlan,'id'|'account_id'|'portfolio_id'|'currency'|'as_of_date'|'exact_cutoff_at'|'market_value'|'total_cash'|'net_assets'|'buying_power'|'mark_source'>&{capital_status:'unavailable'};
export default function VerifiedBrokerMarkOnlyPanel({readOnly=false}:{readOnly?:boolean}){
 const auth=useContext(AuthContext),ctx=useContext(DataContext),confirm=useConfirmAction(),{maskSensitive,maskBalance}=usePrivacyMask();
 const admin=String(auth?.userRole??'').toLowerCase()==='admin',uid=auth?.user?.id;
 const [plan,setPlan]=useState<VerifiedBrokerMarkOnlyPlan|null>(null),[rows,setRows]=useState<MarkRead[]>([]),[status,setStatus]=useState(''),[busy,setBusy]=useState(false);
 const locked=useRef(false);
 const eligible=(ctx?.data.investments??[]).filter(p=>{
  const a=(ctx?.data.accounts??[]).find(x=>x.id===p.accountId);
  return isPersonalWealth(p)&&a&&isPersonalWealth(a)&&a.type==='Investment'&&['SAR','USD'].includes(p.currency??'')&&(!a.currency||a.currency===p.currency)&&(ctx?.data.investments??[]).filter(x=>x.accountId===a.id).length===1;
 });
 const scope=(p:{account_id:string;portfolio_id:string;currency:string})=>eligible.find(x=>x.id===p.portfolio_id&&x.accountId===p.account_id&&x.currency===p.currency);
 const refresh=async()=>{if(!supabase)return;const {data,error}=await supabase.rpc('read_verified_broker_mark_only');if(error)throw error;setRows((data??[]) as MarkRead[])};
 useEffect(()=>{setRows([]);setPlan(null);setStatus('');if(!uid||!readOnly||!supabase)return;let active=true;void supabase.rpc('read_verified_broker_mark_only').then(({data,error})=>{if(active&&!error)setRows((data??[]) as MarkRead[])});return()=>{active=false};},[uid,readOnly]);
 const save=async()=>{if(!admin||!plan||!scope(plan)||!supabase||locked.current)return;locked.current=true;setBusy(true);try{
  const yes=await confirm({title:'Save mark-only broker evidence?',message:'This saves only the dated market and cash observation, not holdings, current cash, external capital, orders or ROI.',confirmLabel:'Save mark-only evidence'});if(!yes)return;
  const {data,error}=await supabase.rpc('record_verified_broker_mark_only',{p:plan});if(error)throw error;
  if(!data?.ok||data.capital_status!=='unavailable'||data.cash_delta!=='0'||data.capital_delta!=='0'||data.ledger_mutated!==false)throw Error('Mark result not verified');
  setStatus('Dated evidence recorded. No financial records changed.');setPlan(null);await refresh();
 }catch(e){setStatus(formatUnknownError(e))}finally{locked.current=false;setBusy(false)}};
 if(!uid||(!readOnly&&!admin))return null;
 const visible=rows.filter(x=>scope(x)&&x.capital_status==='unavailable');
 const display=readOnly?visible.filter((x,i)=>visible.findIndex(y=>y.portfolio_id===x.portfolio_id)===i):visible;
 if(readOnly&&!display.length)return null;
 const show=(r:MarkRead|VerifiedBrokerMarkOnlyPlan)=> <article className="rounded border p-2 my-2 text-sm break-words min-w-0">
  <strong>{maskSensitive?'Private portfolio':scope(r)?.name} · {maskSensitive?'••••':r.as_of_date}</strong>
  <p>Broker mark: {r.mark_source==='official_statement_verified'?'Official statement independently checked':'Owner-confirmed mark'} · historical only</p>
  <p>Equities {maskBalance(r.market_value+' '+r.currency)}; cash {maskBalance(r.total_cash+' '+r.currency)}</p><p className="font-semibold">Net assets {maskBalance(r.net_assets+' '+r.currency)}</p>
  {r.buying_power!==null&&<p>Buying power {maskBalance(r.buying_power+' '+r.currency)} (not total cash)</p>}
  <p>Lifetime ROI unavailable: external capital not fully verified.</p><p className="text-xs">Not a live quote or current account balance. No extra addition to net wealth.</p>
 </article>;
 return <details className="rounded border p-3 min-w-0" open={readOnly||undefined} onToggle={e=>{if(!readOnly&&e.currentTarget.open)void refresh().catch(x=>setStatus(formatUnknownError(x)))}}>
 <summary className="font-semibold text-sm">Dated broker value (capital incomplete)</summary>
 {!readOnly&&<><p className="text-xs">Review a sanitized mark-only JSON. No statement upload or capital inference.</p>
 <label className="block text-sm">Reviewed mark-only file<input aria-label="Reviewed mark-only file" type="file" accept=".json,application/json" disabled={busy} onChange={async e=>{const file=e.target.files?.[0];setPlan(null);if(!file)return;try{if(file.size>12000)throw Error('Sanitized mark-only plan required');const p=parseVerifiedBrokerMarkOnly(await file.text());if(!scope(p))throw Error('Owned exclusive declared currency scope required');setPlan(p);setStatus('Preview only: no financial records changed.')}catch(x){setStatus(formatUnknownError(x))}}}/></label>
 {plan&&<>{show(plan)}<button type="button" disabled={busy} onClick={()=>void save()}>Save reviewed mark only</button><button type="button" disabled={busy} onClick={()=>setPlan(null)}>Cancel preview</button></>}
 </>}
 {display.map(r=><div key={r.id}>{show(r)}</div>)}<p role="status">{status}</p></details>;
}
