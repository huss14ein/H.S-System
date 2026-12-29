import {useContext,useEffect,useState} from 'react';
import {AuthContext} from '../../context/AuthContext';
import {usePrivacyMask} from '../../context/PrivacyContext';
import {useMarketQuoteQuality} from '../../services/marketQuoteQualityStore';
import {VERIFIED_QUOTE_AGE_MS} from '../../services/verifiedQuoteAlerts';
export default function MarketQuoteQualityPanel(){
 const auth=useContext(AuthContext),{maskSensitive}=usePrivacyMask(),rows=useMarketQuoteQuality(auth?.isAdmin?auth.user?.id??null:null),[now,setNow]=useState(Date.now());
 useEffect(()=>{const t=setInterval(()=>setNow(Date.now()),10000);return ()=>clearInterval(t)},[]);
 if(!auth?.isAdmin)return null;
 return <section className="section-card p-3 space-y-2 min-w-0 break-words" aria-label="Market quote source quality"><h2 className="font-semibold">Market quote source quality</h2><p>Individual direct issuer-market timestamps, not retrieval time. A provider fetch or cached mark is not permission to trade. Unsupported or closed sessions, unverified currencies and undated marks are held.</p>
 {maskSensitive?<p>Quote details are hidden in privacy mode.</p>:rows.length===0?<p role="status">No current verified source observations. Cached or simulated marks are not actionable.</p>:rows.map((r,i)=>{const stale=r.sourceAt!==null&&now-r.sourceAt>VERIFIED_QUOTE_AGE_MS;return <article key={r.symbol+':'+i} className="border rounded p-2"><h3>{r.symbol} · {stale?'stale':r.state.replace(/_/g,' ')}</h3><p>{r.provider??'Provider not verified'} · {r.currency??'Currency not verified'} · {r.price===null?'N/A':String(r.price)} · Source time {r.sourceAt===null?'N/A':new Date(r.sourceAt).toISOString()} · Session {r.session??'not verified'}</p></article>})}
 </section>;
}
