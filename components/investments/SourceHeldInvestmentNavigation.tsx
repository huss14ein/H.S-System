import {useContext} from 'react';
import {AuthContext} from '../../context/AuthContext';
import {DataContext} from '../../context/DataContext';
import {usePrivacyMask} from '../../context/PrivacyContext';

const help:Record<string,{summary:string;target:string;action:string}>={
 Overview:{summary:'Account and portfolio marks require independent source evidence before consolidated metrics can be shown.',target:'reviewed-management',action:'Open reviewed investment management'},
 Portfolios:{summary:'Use independently reviewed source records, not estimated portfolio totals or unlinked trade cash.',target:'reviewed-management',action:'Open reviewed investment management'},
 Sukuk:{summary:'Contract principal, payouts and distributions remain separate from expected profits.',target:'reviewed-sukuk',action:'Open reviewed Sukuk activity'},
 'Investment Plan':{summary:'Allocation and execution recommendations are held until actual portfolio exposure, cash and investment evidence are verified. Independent research remains available.',target:'reviewed-research',action:'Open independent research'},
 'Recovery Plan':{summary:'A recovery target cannot rely on unverified loss or cost basis. Review the verified position and risk evidence.',target:'reviewed-risk',action:'Open reviewed risk evidence'},
 'Dividend Tracker':{summary:'Verified distribution records are still available; annual total and yield remain held where source coverage is incomplete.',target:'reviewed-distributions',action:'Open source-backed distributions'},
 'AI Rebalancer':{summary:'No AI-generated allocation or execution suggestion from unknown holdings and cash. Use independent research instead.',target:'reviewed-research',action:'Open independent research'},
 Watchlist:{summary:'Saved symbols and independently verified quote/alert evidence remain separate from portfolio valuation. No stale price or synthetic signal is treated as actionable.',target:'reviewed-market',action:'Open verified market evidence'},
 'Execution History':{summary:'Use reviewed executions and source records; missing relationships are not invented.',target:'reviewed-management',action:'Open reviewed investment management'},
};
export default function SourceHeldInvestmentNavigation({tabs,active,onSelect}:{tabs:readonly string[];active:string;onSelect:(tab:string)=>void}){
 const auth=useContext(AuthContext),ctx=useContext(DataContext),{maskSensitive}=usePrivacyMask();
 const uid=auth?.isAdmin===true?auth.user?.id:null;
 const selected=help[active]??help.Overview;
 const watchlist=uid&&!maskSensitive&&!ctx?.loading&&!ctx?.isBackgroundSyncing?(ctx?.data.watchlist??[]).filter(w=>w.user_id===uid):[];
 return <section className="section-card p-3 space-y-3 min-w-0" aria-label="Source-held investment sections">
  <nav aria-label="Investment sections" className="flex flex-wrap gap-1">
   {tabs.map(tab=><button type="button" key={tab} aria-pressed={active===tab} data-finova-investment-tab={active===tab?tab:undefined} onClick={()=>onSelect(tab)} className={'rounded-lg px-3 py-2 text-sm font-medium '+(active===tab?'bg-primary text-white':'border border-slate-300 text-dark')}>{tab}</button>)}
  </nav>
  <div className="rounded-xl bg-amber-50 border border-amber-200 text-amber-950 p-3" role="status">
   <h2 className="font-semibold">{active} · Source review required</h2>
   <p className="text-sm mt-1">{uid?selected.summary:'Owner-only investment evidence is not available for this role.'}</p>
   {uid&&<button type="button" className="btn-outline mt-3 text-sm" onClick={()=>{const target=document.getElementById(selected.target);target?.focus({preventScroll:true});target?.scrollIntoView({block:'start',behavior:'smooth'});}}>{selected.action}</button>}
  </div>
  {active==='Watchlist'&&uid&&<div className="rounded-xl border p-3"><h3 className="font-medium">Saved watchlist (symbols only)</h3>
   {maskSensitive?<p>Watchlist details hidden in privacy mode.</p>:watchlist.length?<ul className="divide-y">{watchlist.map((w,i)=><li className="py-2 break-words text-sm" key={w.symbol+':'+i}>{w.symbol} · {w.name}</li>)}</ul>:<p className="text-sm">No verified owner-scoped saved symbols available.</p>}
  </div>}
 </section>;
}
