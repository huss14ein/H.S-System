import {useContext,useEffect,useRef,useState} from 'react';
import VerifiedBrokerMarkOnlyPanel from './VerifiedBrokerMarkOnlyPanel';
import {DataContext} from '../../context/DataContext';
import {AuthContext} from '../../context/AuthContext';
import {supabase} from '../../services/supabaseClient';
import {isPersonalWealth} from '../../utils/wealthScope';
import {formatUnknownError} from '../../utils/formatUnknownError';
import {useConfirmAction} from '../../hooks/useConfirmAction';
type Row={id:string;account_id:string;portfolio_id:string;currency:string;as_of_date:string;exact_cutoff_at:string|null;equities_value:number;broker_cash:number;gross_deposits:number;gross_withdrawals:number;total_value:number;net_capital:number;gain_loss:number;roi_percent:number|null;mark_source:string;supersedes_id:string|null};
const empty={portfolio:'',date:'',time:'',equities:'',cash:'',deposits:'',withdrawals:'',markSource:'owner_confirmed',markHash:'',capitalHash:'',supersedes:'',same:false,exclusive:false,capital:false};
const decimal=(x:string)=>/^-?\d+(\.\d{1,2})?$/.test(x);
const hash=(x:string)=>/^[a-f0-9]{64}$/.test(x);
const money=(n:number)=>Number(n).toLocaleString('en-US',{minimumFractionDigits:2,maximumFractionDigits:2});
function CapitalVerifiedBrokerSnapshotPanel({readOnly=false}:{readOnly?:boolean}){
 const ctx=useContext(DataContext),auth=useContext(AuthContext),confirm=useConfirmAction();
 const admin=String(auth?.userRole??'').toLowerCase()==='admin';
 const userId=auth?.user?.id;
 const portfolios=(ctx?.data.investments??[]).flatMap(p=>{
  const account=(ctx?.data.accounts??[]).find(a=>a.id===p.accountId);
  if(!isPersonalWealth(p)||!['SAR','USD'].includes(p.currency??'')||(ctx?.data.investments??[]).filter(v=>v.accountId===p.accountId).length!==1||!account||account.type!=='Investment'||!account.currency||!['SAR','USD'].includes(account.currency)||!isPersonalWealth(account))return [];
  return [{...p,statementCurrency:account.currency}];
 });
 const [rows,setRows]=useState<Row[]>([]),[f,setF]=useState(empty),[busy,setBusy]=useState(false),[status,setStatus]=useState('');
 const lock=useRef(false),id=useRef<string|null>(null);
 const edit=<K extends keyof typeof empty>(k:K,v:(typeof empty)[K])=>{setF(old=>({...old,[k]:v,...(['same','exclusive','capital'].includes(k)?{}:{same:false,exclusive:false,capital:false})}));id.current=null;setStatus('');};
 const read=async()=>{if(!supabase)return;const {data,error}=await supabase.from('broker_statement_snapshots').select('id,account_id,portfolio_id,currency,as_of_date,exact_cutoff_at,equities_value,broker_cash,gross_deposits,gross_withdrawals,total_value,net_capital,gain_loss,roi_percent,mark_source,supersedes_id').order('as_of_date',{ascending:false}).limit(300);if(error)throw error;setRows((data??[]) as Row[]);};
 useEffect(()=>{
  setRows([]);setStatus('');
  if(!readOnly||!supabase||!userId)return;
  let active=true;
  void supabase.from('broker_statement_snapshots').select('id,account_id,portfolio_id,currency,as_of_date,exact_cutoff_at,equities_value,broker_cash,gross_deposits,gross_withdrawals,total_value,net_capital,gain_loss,roi_percent,mark_source,supersedes_id').eq('user_id',userId).order('as_of_date',{ascending:false}).order('created_at',{ascending:false}).limit(300)
   .then(({data,error})=>{if(!active)return;if(error)setStatus('Broker statement evidence unavailable.');else setRows((data??[]) as Row[]);});
  return()=>{active=false;};
 },[readOnly,userId,auth?.userRole]);
 const active=rows.filter(r=>!rows.some(s=>s.supersedes_id===r.id)&&portfolios.some(p=>p.id===r.portfolio_id&&p.accountId===r.account_id));
 const sorted=active.slice().sort((a,b)=>b.as_of_date.localeCompare(a.as_of_date)||String(b.exact_cutoff_at??'').localeCompare(String(a.exact_cutoff_at??'')));
 const display=readOnly?sorted.filter((r,i)=>sorted.findIndex(s=>s.portfolio_id===r.portfolio_id)===i):sorted;
 async function save(){
  if(!admin||!supabase||lock.current)return;
  lock.current=true;setBusy(true);
  try{
   const p=portfolios.find(x=>x.id===f.portfolio);
   if(!p||!f.date||!(f.same&&f.exclusive&&f.capital)||![f.equities,f.cash,f.deposits,f.withdrawals].every(decimal)||[f.equities,f.deposits,f.withdrawals].some(x=>Number(x)<0)||!hash(f.markHash)||!hash(f.capitalHash))throw Error('Complete same-cutoff mark and capital evidence required.');
   if(f.time&&!/^\d{2}:\d{2}$/.test(f.time))throw Error('Invalid Saudi cutoff time.');
   const yes=await confirm({title:'Record dated broker statement snapshot?',message:'This records exact arithmetic using the supplied evidence at that cutoff. It does not change live prices, account balances, trades, external capital, or aggregate net worth. It is never a live value.',confirmLabel:'Save dated snapshot'});
   if(!yes)return;
   id.current??=crypto.randomUUID();
   const {data:r,error}=await supabase.rpc('record_broker_statement_snapshot',{p_id:id.current,p_account:p.accountId,p_portfolio:p.id,p_currency:p.statementCurrency,p_as_of:f.date,p_exact_cutoff:f.time?f.date+'T'+f.time+':00+03:00':null,p_equities:f.equities,p_cash:f.cash,p_deposits:f.deposits,p_withdrawals:f.withdrawals,p_mark_source:f.markSource,p_mark_hash:f.markHash,p_capital_hash:f.capitalHash,p_same_cutoff_verified:f.same,p_exclusive_equities_verified:f.exclusive,p_capital_verified:f.capital,p_supersedes:f.supersedes||null});
   if(error)throw error;if(!r?.ok||Number(r.cash_delta)!==0||Number(r.capital_delta)!==0)throw Error('Snapshot outcome unverified. Retry unchanged.');
   setStatus('Dated snapshot saved. No ledger changes.');id.current=null;setF(empty);
   try{await read()}catch{setStatus('Snapshot saved; refresh failed. Reopen to verify.');}
  }catch(e){setStatus(formatUnknownError(e));}finally{lock.current=false;setBusy(false)}
 }
 if(!readOnly&&!admin)return null;
 if(readOnly&&!display.length)return null;
 const inp=(label:string,k:keyof typeof empty,type='text')=><label className="block text-xs">{label}<input className="input-base w-full" aria-label={label} type={type} value={String(f[k])} onChange={e=>edit(k,e.target.value as never)}/></label>;
 return <details className={readOnly?"rounded-2xl border border-indigo-200 bg-indigo-50/50 p-3 shadow-sm w-full min-w-0":"border rounded p-3"} aria-label="Dated broker statement snapshots" open={readOnly||undefined} onToggle={e=>{if(!readOnly&&e.currentTarget.open)void read().catch(x=>setStatus(formatUnknownError(x)));}}>
  <summary className="font-semibold text-sm text-slate-900">Dated broker statement value and ROI</summary>
  <p className="text-xs my-2">Frozen historical snapshot, never a live quote or aggregate addition. ROI is simple return versus verified net external capital at the stated cutoff (not annualized or time-weighted). Owner-confirmed marks are not independently verified.</p>
  {!readOnly&&<fieldset disabled={busy} className="grid grid-cols-1 sm:grid-cols-2 gap-2">
   <label>Broker account portfolio<select aria-label="Broker account portfolio" value={f.portfolio} onChange={e=>edit('portfolio',e.target.value)}><option value="">Choose exclusive account total</option>{portfolios.map(p=><option key={p.id} value={p.id}>{p.name} · statement {p.statementCurrency} · book {p.currency}</option>)}</select></label>
   {inp('Statement as-of date','date','date')}{inp('Exact cutoff time Saudi (optional)','time','time')}
   {inp('Equities only value','equities')}{inp('Broker cash at same cutoff','cash')}{inp('Verified gross external deposits','deposits')}{inp('Verified gross external withdrawals','withdrawals')}
   <label>Mark provenance<select value={f.markSource} onChange={e=>edit('markSource',e.target.value)}><option value="owner_confirmed">Owner confirmed</option><option value="official_statement_verified">Official statement independently checked</option></select></label>
   {inp('Mark evidence SHA-256','markHash')}{inp('Capital evidence SHA-256','capitalHash')}
   <label>Correction replaces<select value={f.supersedes} onChange={e=>edit('supersedes',e.target.value)}><option value="">New cutoff</option>{active.filter(r=>r.portfolio_id===f.portfolio).map(r=><option key={r.id} value={r.id}>{r.as_of_date} · {money(r.total_value)}</option>)}</select></label>
   <label><input type="checkbox" checked={f.same} onChange={e=>edit('same',e.target.checked)}/>All four statement amounts are in the selected broker account statement currency (not the portfolio book currency), at the exact common cutoff, with no missing capital flows. No automatic FX.</label>
   <label><input type="checkbox" checked={f.exclusive} onChange={e=>edit('exclusive',e.target.checked)}/>Equities exclude broker cash; values cover entire account only once.</label>
   <label><input type="checkbox" checked={f.capital} onChange={e=>edit('capital',e.target.checked)}/>External capital independently checked against broker statement; no dividend/trade counted as contribution.</label>
   <button type="button" disabled={!(f.same&&f.exclusive&&f.capital)} onClick={()=>void save()}>Record dated broker snapshot</button>
  </fieldset>}
  {display.map(r=><article key={r.id} className="border border-slate-200 bg-white rounded-xl p-3 my-2 text-sm min-w-0 break-words" style={{overflowWrap:"anywhere"}}>
   <strong>{portfolios.find(p=>p.id===r.portfolio_id)?.name} · {r.as_of_date}</strong>{r.exact_cutoff_at&&<p>Cutoff: {new Date(r.exact_cutoff_at).toLocaleString('en-GB',{timeZone:'Asia/Riyadh'})} Saudi time</p>}
   <p className="text-xs">Statement currency {r.currency} · portfolio book {portfolios.find(p=>p.id===r.portfolio_id)?.currency} · no FX conversion</p>
   <p>{r.mark_source==='owner_confirmed'?'Owner-confirmed mark':'Official statement mark independently checked'} · Capital statement verified · Historical only</p>
   <p>Equities {money(r.equities_value)} {r.currency} + cash {money(r.broker_cash)} {r.currency}</p>
   <p className="font-medium">Total {money(r.total_value)} {r.currency}</p><p>Net external capital {money(r.net_capital)} {r.currency}</p>
   <p className="font-semibold tabular-nums">Gain/loss {money(r.gain_loss)} {r.currency} · ROI {r.roi_percent==null?'Unavailable (net capital not positive)':money(r.roi_percent)+'%'}</p>
  </article>)}
  <p role="status">{status}</p>
 </details>;
}

export default function BrokerStatementSnapshotPanel({readOnly=false}:{readOnly?:boolean}){
 return <><CapitalVerifiedBrokerSnapshotPanel readOnly={readOnly}/><VerifiedBrokerMarkOnlyPanel readOnly={readOnly}/></>;
}
