import {useContext,useEffect,useState} from 'react';
import {AuthContext} from '../../context/AuthContext';import {usePrivacyMask} from '../../context/PrivacyContext';import {supabase} from '../../services/supabaseClient';
type R=Record<string,unknown>;
const decimal=(v:unknown)=>typeof v==='string'&&/^-?\d+(\.\d+)?$/.test(v);
const valid=(r:R)=>r.status==='reviewed_owner_dated_native_dividend_bridge'&&r.applied===true&&r.current_cash_confirmed===true&&r.historical_roi_unchanged===true&&r.current_roi_available===false&&Array.isArray(r.receipt_rows)&&['original_native_dividends_sar','historic_owner_receipts_sar','revised_historical_dividends_sar','original_neutral_sar','revised_historical_neutral_sar','historical_cash_sar','historical_gain_sar','historical_capital_sar','later_receipts_sar','current_observed_cash_sar'].every(k=>decimal(r[k]));
export default function RecoveredOwnerDatedDividendPanel(){const auth=useContext(AuthContext),{maskSensitive}=usePrivacyMask();return auth?.user?.id&&auth.isAdmin===true&&auth.isApproved===true&&!maskSensitive?<OwnerRecoveredOwnerDatedDividendPanel key={auth.user.id}/>:null;}
function OwnerRecoveredOwnerDatedDividendPanel(){
 const auth=useContext(AuthContext),uid=auth?.user?.id;const {maskBalance,maskSensitive}=usePrivacyMask();const [rows,setRows]=useState<R[]>([]);
 useEffect(()=>{let active=true;setRows([]);if(uid&&supabase)void supabase.rpc('read_my_recovered_owner_dated_dividends').then(({data,error})=>{if(active&&!error&&Array.isArray(data))setRows(data as R[]);});return()=>{active=false;};},[uid]);if(!rows.length)return null;
 const money=(v:unknown)=>maskBalance(String(v)+' SAR');
 return <section aria-label="Owner-confirmed dated native dividends" className="rounded-xl border border-indigo-200 bg-indigo-50/50 p-3 text-sm space-y-2 min-w-0 break-words">
  <h3 className="font-semibold">Owner-confirmed dated dividends</h3>
  {rows.map((r,i)=><article key={String(r.review_id??i)} className="rounded-lg bg-white p-3 space-y-1">{valid(r)?<>
   {(r.receipt_rows as R[]).map((n,j)=><div key={j} className="rounded-lg p-2 bg-slate-50 text-xs"><p className="font-semibold">{maskSensitive?'••••':String(n.symbol)} · {money(n.amount_sar)} · {maskSensitive?'••••':String(n.owner_reported_date)}</p><p>Receipt date/time reported by owner, not a verified issuer timestamp. {n.historical_mark_already_includes_cash===true?'Already in historical cash; no new cash movement.':<>New cash movement {money(n.cash_effect_sar)}.</>}</p></div>)}
   <p>{String(r.qcom_or_other_prior_duplicates_excluded)} prior receipt notification excluded as duplicate.</p>
   <p className="font-semibold">Confirmed current cash {money(r.current_observed_cash_sar)} · {maskSensitive?'••••':String(r.current_cash_observed_at).slice(0,10)}</p>
   <p>Historical mark ({maskSensitive?'••••':String(r.historical_date)}) cash {money(r.historical_cash_sar)} · gain/loss {money(r.historical_gain_sar)} · capital {money(r.historical_capital_sar)} unchanged.</p>
   <p>Original statement dividends {money(r.original_native_dividends_sar)} + historical owner receipt {money(r.historic_owner_receipts_sar)} = revised dated attribution {money(r.revised_historical_dividends_sar)}.</p>
   <p>Original observed difference {money(r.original_neutral_sar)} → residual {money(r.revised_historical_neutral_sar)}; not an expense, fee or FX adjustment.</p>
   <p className="text-xs">Current equity mark and current ROI unavailable. Original historical total and prior source rows remain unchanged.</p>
  </>:<p role="alert">Dated div​idend/current cash source changed; recheck required. No current value substituted.</p>}</article>)}
 </section>;
}

