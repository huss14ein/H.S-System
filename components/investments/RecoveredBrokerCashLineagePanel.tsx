import {useContext,useEffect,useState} from 'react';
import {AuthContext} from '../../context/AuthContext';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {supabase} from '../../services/supabaseClient';
type R=Record<string,unknown>;
const decimal=(x:unknown)=>typeof x==='string'&&/^-?\d+(\.\d+)?$/.test(x);
const valid=(r:R)=>r.status==='independent_current_cash_observation'&&r.current_cash_confirmed===true&&r.current_roi_available===false&&r.current_equity_mark_available===false&&r.neutral_is_transaction===false&&r.financial_posting===false&&['historical_cash_sar','previous_cash_sar','observed_cash_sar','observed_receipt_total_sar','unclassified_observed_difference_sar'].every(k=>decimal(r[k]));
export default function RecoveredBrokerCashLineagePanel(){const auth=useContext(AuthContext),{maskSensitive}=usePrivacyMask();return auth?.user?.id&&auth.isAdmin===true&&auth.isApproved===true&&!maskSensitive?<OwnerRecoveredBrokerCashLineagePanel key={auth.user.id}/>:null;}
function OwnerRecoveredBrokerCashLineagePanel(){
 const auth=useContext(AuthContext),uid=auth?.user?.id;const {maskBalance,maskSensitive}=usePrivacyMask();const [rows,setRows]=useState<R[]>([]);
 useEffect(()=>{let active=true;setRows([]);if(uid&&supabase)void supabase.rpc('read_my_recovered_broker_cash_lineage').then(({data,error})=>{if(active&&!error&&Array.isArray(data))setRows(data as R[]);});return()=>{active=false;};},[uid]);
 if(!rows.length)return null;
 const money=(r:R,key:string)=>maskBalance(String(r[key])+' SAR');
 return <section aria-label="Independent dated broker cash" className="rounded-xl border border-indigo-200 bg-indigo-50/50 p-3 text-sm space-y-2 min-w-0 break-words">
 <h3 className="font-semibold">Independent dated broker cash</h3>
 {rows.map((r,i)=><article className="bg-white p-3 rounded-lg space-y-1" key={String(r.observation_id??i)}>{valid(r)?<>
 <p className="font-semibold">Current source cash {money(r,'observed_cash_sar')} · {maskSensitive?'••••':String(r.observed_date)}</p>
 <p>Previous dated cash {money(r,'previous_cash_sar')} · {maskSensitive?'••••':String(r.previous_observed_date)}</p>
 <p>New verified receipt source {money(r,'observed_receipt_total_sar')}</p>
 <p>Observed unexplained difference {money(r,'unclassified_observed_difference_sar')} (not a transaction, fee, profit or new capital).</p>
 <p>Historical mark cash {money(r,'historical_cash_sar')} · {maskSensitive?'••••':String(r.historical_mark_date)} remains unchanged. Current equities and ROI unavailable without a same-cutoff equity mark and complete evidence.</p>
 </>:<p role="alert">Current cash source changed; recheck required. No current balance or ROI substituted.</p>}</article>)}</section>;
}

