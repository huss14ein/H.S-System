import {useContext,useEffect,useMemo,useState} from 'react';
import {AuthContext} from '../context/AuthContext';
import {usePrivacyMask} from '../context/PrivacyContext';
import {supabase} from '../services/supabaseClient';
import {reviewEarmarkedCommitments,type EarmarkedAllocation,type EarmarkedAssetView,type CommitmentNeed} from '../services/earmarkedCommitmentFunding';
const fmt=(n:number|null)=>n===null?'N/A':new Intl.NumberFormat('en-US',{minimumFractionDigits:2,maximumFractionDigits:2}).format(n/100)+' SAR';
type Source={status:'reviewed_snapshot'|'not_available';new_cash_posting:false;new_asset:false;as_of?:string;review?:{needs:CommitmentNeed[];assets:EarmarkedAssetView[];allocations:EarmarkedAllocation[]}};
export default function EarmarkedCommitmentReview({year}:{year:number}){
 const auth=useContext(AuthContext),uid=auth?.user?.id,owner=!!uid&&auth?.isAdmin===true,{maskSensitive}=usePrivacyMask();
 const [data,setData]=useState<{uid:string,year:number,source:Source}|null>(null),[failed,setFailed]=useState(false);
 useEffect(()=>{
  setData(null);setFailed(false);
  if(!uid||!owner||maskSensitive||!supabase)return;
  let active=true;
  void supabase.rpc('read_my_earmarked_commitment_review',{p_year:year}).then(({data,error})=>{
   if(!active)return;
   if(error||!data||data.new_cash_posting!==false||data.new_asset!==false){setFailed(true);return;}
   setData({uid,year,source:data as Source});
  });
  return()=>{active=false;};
 },[uid,owner,year,maskSensitive]);
 const source=data?.uid===uid&&data?.year===year?data.source:null;
 const rows=useMemo(()=>{try{
  if(source?.status!=='reviewed_snapshot'||!source?.as_of||!source.review)return null;
  return reviewEarmarkedCommitments(source.review.needs,source.review.assets,source.review.allocations,source.as_of);
 }catch{return null}},[source]);
 const today=new Intl.DateTimeFormat('en-CA',{timeZone:'Asia/Riyadh',year:'numeric',month:'2-digit',day:'2-digit'}).format(new Date());
 if(!owner)return null;
 return <section className="rounded-xl border p-3 space-y-2 min-w-0" aria-label="Earmarked commitment funding">
  <h3 className="font-semibold text-lg">Earmarked investment &amp; liquidity</h3>
  <p className="text-xs text-slate-600">An earmark is a purpose assigned to existing cash or investment assets. It does not create a new asset, expense, income, sale or transfer.</p>
  {maskSensitive?<p>Funding details hidden in privacy mode.</p>:!rows?<p role="status">{failed||source?.status==='reviewed_snapshot'?'Source evidence incomplete or inconsistent.':'No reviewed asset designation evidence for this year.'} Confirmed available cash: N/A; do not assume the obligation is funded.</p>:<>
  <p className="text-xs">Source observation: {source?.as_of}. {source?.as_of!==today?'Historical snapshot: current availability N/A.':'Snapshot values only; confirm cash remains available before payment.'}</p>
  {rows.map(r=><article key={r.id} className="rounded-xl border p-3">
   <p className="font-semibold">{r.id} · Funds ready by {r.readyBy}</p>
   <dl className="grid grid-cols-1 sm:grid-cols-2 gap-2 text-sm"><div><dt>Required</dt><dd>{fmt(r.requiredMinor)}</dd></div><div><dt>Principal earmarked</dt><dd>{fmt(r.principalMinor)}</dd></div><div><dt>Designated value</dt><dd>{fmt(r.currentDesignatedValueMinor)}</dd></div><div><dt>Gain / loss</dt><dd>{fmt(r.gainOrLossMinor)}</dd></div><div><dt>Cash at observation</dt><dd>{fmt(r.confirmedCashMinor)}</dd></div><div><dt>Cash gap at observation</dt><dd>{fmt(r.cashFundingGapMinor)}</dd></div></dl>
   {(r.needsLiquidityReview||source?.as_of!==today)&&<p className="text-xs text-amber-800 font-semibold">Liquidity review required before commitment date. Do not count invested value as cash.</p>}
   {r.flexibilityNote&&<p className="text-xs">{r.flexibilityNote}</p>}
  </article>)}
  </>}
 </section>;
}
