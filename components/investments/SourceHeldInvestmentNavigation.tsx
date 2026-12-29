import SourceHeldWatchlistEditor from './SourceHeldWatchlistEditor';
import RecordedWealthArchive from './RecordedWealthArchive';
import SourceRecordedHoldingWorkspace from './SourceRecordedHoldingWorkspace';
import {useContext} from 'react';
import {AuthContext} from '../../context/AuthContext';

const help:Record<string,{summary:string;target:string;action:string}>={
 Overview:{summary:'Account and portfolio marks require independent source evidence before consolidated metrics can be shown.',target:'reviewed-management',action:'Open reviewed investment management'},
 Portfolios:{summary:'Inspect owner-scoped recorded holdings and explicitly linked history; independent source marks remain separate.',target:'recorded-holdings',action:'Open recorded holdings'},
 Sukuk:{summary:'Contract principal, payouts and distributions remain separate from expected profits.',target:'reviewed-sukuk',action:'Open reviewed Sukuk activity'},
 'Investment Plan':{summary:'Allocation and execution recommendations are held until actual portfolio exposure, cash and investment evidence are verified. Independent research remains available.',target:'reviewed-research',action:'Open independent research'},
 'Recovery Plan':{summary:'Inspect recorded positions and separate hypothetical break-even scenarios from verified risk evidence.',target:'recorded-holdings',action:'Open recorded recovery workspace'},
 'Dividend Tracker':{summary:'Verified distribution records are still available; annual total and yield remain held where source coverage is incomplete.',target:'reviewed-distributions',action:'Open source-backed distributions'},
 'AI Rebalancer':{summary:'No AI-generated allocation or execution suggestion from unknown holdings and cash. Use independent research instead.',target:'reviewed-research',action:'Open independent research'},
 Watchlist:{summary:'Saved symbols and independently verified quote/alert evidence remain separate from portfolio valuation. No stale price or synthetic signal is treated as actionable.',target:'reviewed-market',action:'Open verified market evidence'},
 'Execution History':{summary:'Inspect explicitly linked recorded executions by holding and account; missing relationships are not invented.',target:'recorded-holdings',action:'Open recorded execution history'},
};
export default function SourceHeldInvestmentNavigation({tabs,active,onSelect}:{tabs:readonly string[];active:string;onSelect:(tab:string)=>void}){
 const auth=useContext(AuthContext);
 const uid=auth?.isAdmin===true?auth.user?.id:null;
 const selected=help[active]??help.Overview;
 return <section className="section-card p-3 space-y-3 min-w-0" aria-label="Source-held investment sections">
  <nav aria-label="Investment sections" className="flex flex-wrap gap-1">
   {tabs.map(tab=><button type="button" key={tab} aria-pressed={active===tab} data-finova-investment-tab={active===tab?tab:undefined} onClick={()=>onSelect(tab)} className={'rounded-lg px-3 py-2 text-sm font-medium '+(active===tab?'bg-primary text-white':'border border-slate-300 text-dark')}>{tab}</button>)}
  </nav>
  <div className="rounded-xl bg-amber-50 border border-amber-200 text-amber-950 p-3" role="status">
   <h2 className="font-semibold">{active} · Source review required</h2>
   <p className="text-sm mt-1">{uid?selected.summary:'Owner-only investment evidence is not available for this role.'}</p>
   {uid&&<button type="button" className="btn-outline mt-3 text-sm" onClick={()=>{const target=document.getElementById(selected.target);target?.focus({preventScroll:true});target?.scrollIntoView({block:'start',behavior:'smooth'});}}>{selected.action}</button>}
  </div>
  {['Overview','Portfolios','Execution History','Recovery Plan'].includes(active)&&uid&&<SourceRecordedHoldingWorkspace history={active==='Execution History'}/>}
  {active==='Overview'&&uid&&<RecordedWealthArchive/>}
  {active==='Watchlist'&&uid&&<SourceHeldWatchlistEditor/>}
 </section>;
}
