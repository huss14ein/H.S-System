import {useContext,useEffect,useState} from 'react';
import {AuthContext} from '../../context/AuthContext';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {DataContext} from '../../context/DataContext';
import {supabase} from '../../services/supabaseClient';
type Receipt={alert_id:string;symbol:string;currency:string;provider:string;session:string;price:string;target:string;source_at:string;observed_at:string};
export default function VerifiedQuoteAlertStatusPanel(){
 const auth=useContext(AuthContext),ctx=useContext(DataContext),{maskSensitive}=usePrivacyMask(),owner=auth?.isAdmin===true?auth.user?.id:null;
 const [result,setResult]=useState<{owner:string;ready:boolean;rows:Receipt[]}>({owner:'',ready:false,rows:[]});
 useEffect(()=>{let alive=true;setResult({owner:'',ready:false,rows:[]});if(!owner||!supabase)return;
   const load=async()=>{const {data,error}=await supabase!.rpc('read_my_verified_price_alert_receipts');if(alive)setResult({owner,ready:!error&&Array.isArray(data),rows:!error&&Array.isArray(data)?data.filter(r=>typeof r?.alert_id==='string'&&r.currency==='USD'&&r.provider==='finnhub'&&r.financial_posting===false&&r.external_delivery===false&&typeof r.source_at==='string'&&Number.isFinite(Date.parse(r.source_at))):[]});};void load();window.addEventListener('finova:verified-price-alert-receipt',load);return()=>{alive=false;window.removeEventListener('finova:verified-price-alert-receipt',load);};},[owner]);
 if(!owner)return null;
 if(maskSensitive)return <section className="section-card p-3" aria-label="Verified market alert source status"><h2 className="font-semibold">Verified market alert source status</h2><p>Alert amounts and symbols hidden in privacy mode.</p></section>;
 const configured=(ctx?.data.priceAlerts??[]).filter(a=>a.user_id===owner),rows=result.owner===owner?result.rows:[],receiptIds=new Set(rows.map(r=>r.alert_id));
 return <section className="rounded-xl border border-slate-200 bg-white p-4 space-y-2" aria-label="Verified market alert source status">
   <h2 className="font-semibold">Verified market alert source status</h2>
   <p className="text-sm text-slate-700">Only two fresh, ordered native USD source quotes in the same explicitly open Finnhub session can create a one-time crossing receipt. No cached, simulated, AI, closed-market or missing-time alert. No trades or external notifications are sent.</p>
   <p className="text-sm text-slate-600">SAR, cross-currency and planned-trade target alerts are held until their own verified source timestamps, currency and trigger evidence are available. Manual dated NAV and retirement marks remain separate.</p>
   <p className="text-sm">{configured.filter(a=>a.status==='active').length} active configured targets · {configured.filter(a=>a.status==='triggered'&&!receiptIds.has(a.id)).length} historical statuses without verified receipt</p>
   {result.owner!==owner||!result.ready?<p className="text-sm text-amber-800">Verified receipt source unavailable. No historical status promoted to a verified alert.</p>:<p className="text-sm">{rows.length} recorded source crossing receipts</p>}
   {configured.length>0&&<ul className="space-y-1">{configured.map(a=><li key={a.id} className="break-words text-sm">{a.symbol} · {String(a.targetPrice)} {a.currency??'currency unverified'} · {receiptIds.has(a.id)?'source receipt recorded':a.status==='active'?'configured, awaiting verified crossing':'historical status, evidence unavailable'}</li>)}</ul>}
   {!!rows.length&&<ul className="space-y-1">{rows.map(r=><li key={r.alert_id} className="break-words text-sm">{r.symbol} · {r.price} USD · {r.session} · source time {r.source_at} (observed {r.observed_at})</li>)}</ul>}
 </section>;
}
