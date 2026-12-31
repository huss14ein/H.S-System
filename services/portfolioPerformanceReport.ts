import Decimal from 'decimal.js';
import type {FinancialData} from '../types';
import {isCapitalInvestmentDeposit,isCapitalInvestmentWithdrawal} from './reconciliation/cashDelta';
import {isPersonalWealth} from '../utils/wealthScope';
import {financialMonthRange,financialMonthRangeFromKey,addMonthsToKey} from '../utils/financialMonth';
export type PeriodKind='month'|'quarter'|'year'|'custom';
export type StatementMark={id:string;account_id:string;portfolio_id:string;currency:string;as_of_date:string;exact_cutoff_at:string|null;equities_value:number|string;broker_cash:number|string;gross_deposits:number|string;gross_withdrawals:number|string;total_value:number|string;net_capital:number|string;gain_loss:number|string;roi_percent:number|string|null;mark_source:string;supersedes_id:string|null};
const validDate=(s:string)=>/^\d{4}-\d{2}-\d{2}$/.test(s)&&Number.isFinite(Date.parse(s+'T00:00:00Z'))&&new Date(s+'T00:00:00Z').toISOString().slice(0,10)===s;
const day=(d:Date)=>[d.getFullYear(),String(d.getMonth()+1).padStart(2,'0'),String(d.getDate()).padStart(2,'0')].join('-');
const previousDay=(s:string)=>{const d=new Date(s+'T00:00:00Z');d.setUTCDate(d.getUTCDate()-1);return d.toISOString().slice(0,10)};
export const periodFor=(kind:Exclude<PeriodKind,'custom'>,year:number,dayOfMonth:number,month=1)=>{
 if(!Number.isInteger(year)||year<1900||year>2100)return {start:'',end:''};
 const n=kind==='year'?12:kind==='quarter'?3:1;
 const first=kind==='year'?0:kind==='quarter'?Math.floor((month-1)/3)*3:month-1;
 // Fiscal labels represent the calendar month in which a cycle ends.
 const anchor=financialMonthRange(new Date(year,0,1,12),dayOfMonth).key;
 const start=financialMonthRangeFromKey(addMonthsToKey(anchor,first),dayOfMonth).start;
 const end=financialMonthRangeFromKey(addMonthsToKey(anchor,first+n-1),dayOfMonth).end;
 return {start:day(start),end:day(end)};
};
const d=(x:unknown)=>{try{if(x===null||x===undefined||x==='')return null;const n=new Decimal(String(x));return n.isFinite()?n:null}catch{return null}};
const money=(x:Decimal)=>x.toFixed(2);
const esc=(x:unknown)=>String(x??'Unavailable').replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;').replace(/"/g,'&quot;');
const eod=(m:StatementMark)=>{if(!m.exact_cutoff_at)return false;const t=new Date(m.exact_cutoff_at);if(!Number.isFinite(t.getTime()))return false;const local=new Date(t.getTime()+3*60*60*1000).toISOString();return local.slice(0,10)===m.as_of_date&&local.slice(11,16)==='23:59'};
const recognized=(m:StatementMark)=>['SAR','USD'].includes(m.currency)&&validDate(m.as_of_date)&&['owner_confirmed','official_statement_verified'].includes(m.mark_source)&&[m.total_value,m.gross_deposits,m.gross_withdrawals].every(v=>d(v)!==null);
export function portfolioReportChoices(data:FinancialData,owner:string){const portfolios=(data.investments??[]).filter(p=>p.user_id===owner&&isPersonalWealth(p));const unlinked=(data.accounts??[]).filter(a=>a.user_id===owner&&isPersonalWealth(a)&&a.type==='Investment'&&!(data.investments??[]).some(p=>p.accountId===a.id)).map(a=>({id:'account:'+a.id,name:a.name+' (account only)'}));return [...portfolios.map(p=>({id:p.id,name:p.name})),...unlinked]}
export const buildPortfolioPerformanceReport=(data:FinancialData,owner:string,marks:StatementMark[],start:string,end:string,selected='all')=>{
 if(!owner||!validDate(start)||!validDate(end)||start>end)return null;
 const all=(data.investments??[]).filter(p=>p.user_id===owner&&isPersonalWealth(p));
 const portfolios=all.filter(p=>selected==='all'||p.id===selected);
 const active=marks.filter(m=>!marks.some(x=>x.supersedes_id===m.id)&&recognized(m));
 const rows=portfolios.map(p=>{
  const account=(data.accounts??[]).find(a=>a.id===p.accountId&&a.user_id===owner&&isPersonalWealth(a));
  const exclusive=all.filter(x=>x.accountId===p.accountId).length===1&&(data.investments??[]).filter(x=>x.accountId===p.accountId).length===1;
  const observations=active.filter(m=>exclusive&&account?.type==='Investment'&&account.currency===m.currency&&m.account_id===p.accountId&&m.portfolio_id===p.id&&m.as_of_date<=end);
  const boundary=(date:string)=>{const v=observations.filter(m=>m.as_of_date===date);return v.length===1?v[0]:null};
  const open=boundary(previousDay(start)),close=boundary(end);
  const sorted=observations.slice().sort((a,b)=>b.as_of_date.localeCompare(a.as_of_date));
  const latest=sorted.length>0?sorted[0]!:null;
  let result:null|{currency:string;opening:string;closing:string;contributions:string;withdrawals:string;change:string;openingCutoff:string|null;closingCutoff:string|null;source:string}=null;
  if(open&&close&&open.currency===close.currency&&eod(open)&&eod(close)){
   const netIn=d(close.gross_deposits)!.minus(d(open.gross_deposits)!);
   const netOut=d(close.gross_withdrawals)!.minus(d(open.gross_withdrawals)!);
   if(netIn.gte(0)&&netOut.gte(0))result={currency:close.currency,opening:money(d(open.total_value)!),closing:money(d(close.total_value)!),contributions:money(netIn),withdrawals:money(netOut),change:money(d(close.total_value)!.minus(d(open.total_value)!).minus(netIn).plus(netOut)),openingCutoff:open.exact_cutoff_at,closingCutoff:close.exact_cutoff_at,source:open.mark_source===close.mark_source?close.mark_source:'mixed provenance'};
  }
  const bookCurrency=p.sourceRecordedCurrency??null;
  const txs=(data.investmentTransactions??[]).filter(t=>t.user_id===owner&&t.portfolioId===p.id&&t.accountId===p.accountId&&validDate(t.date)&&t.date>=start&&t.date<=end&&(t.type==='dividend'||t.type==='dividend_reversal'));
  const duplicate=txs.some(t=>txs.filter(x=>x.id===t.id).length!==1||!t.id);
  const invalid=txs.some(t=>!bookCurrency||t.currency!==bookCurrency||!d(t.total));
  const dividends=!duplicate&&!invalid&&txs.length?{currency:bookCurrency!,net:money(txs.reduce((s,t)=>s.plus(d(t.total)!.abs().times(t.type==='dividend'?1:-1)),new Decimal(0))),count:txs.length}:null;
  const cashRows=(data.investmentTransactions??[]).filter(t=>t.user_id===owner&&t.portfolioId===p.id&&t.accountId===p.accountId&&validDate(t.date)&&t.date>=start&&t.date<=end&&(isCapitalInvestmentDeposit(t)||isCapitalInvestmentWithdrawal(t)));
  const recordedCapital=['SAR','USD'].map(currency=>{
   const scoped=cashRows.filter(t=>t.currency===currency);
   if(!scoped.length||scoped.some(t=>!t.id||cashRows.filter(x=>x.id===t.id).length!==1||!d(t.total)))return null;
   const sum=(type:'deposit'|'withdrawal')=>money(scoped.filter(t=>t.type===type).reduce((s,t)=>s.plus(d(t.total)!.abs()),new Decimal(0)));
   return {currency,contributions:sum('deposit'),withdrawals:sum('withdrawal'),count:scoped.length};
  }).filter(x=>x!==null);
  return {id:p.id,name:p.name,bookCurrency,latest,period:result,dividends,recordedCapital};
 });
 for(const p of portfolioReportChoices(data,owner).filter(p=>p.id.startsWith('account:')&&(selected==='all'||p.id===selected)))rows.push({id:p.id,name:p.name,bookCurrency:null,latest:null,period:null,dividends:null,recordedCapital:[]});
 const groups=['SAR','USD'].map(currency=>{
  const matching=rows.filter(r=>r.period?.currency===currency),first=matching[0]?.period;
  const sameCutoff=!!first&&matching.every(r=>r.period!.openingCutoff===first.openingCutoff&&r.period!.closingCutoff===first.closingCutoff);
  const sum=(k:'opening'|'closing'|'contributions'|'withdrawals'|'change')=>money(matching.reduce((s,r)=>s.plus(r.period![k]),new Decimal(0)));
  return {currency,covered:matching.length,total:rows.length,sameCutoff,totals:sameCutoff?{opening:sum('opening'),closing:sum('closing'),contributions:sum('contributions'),withdrawals:sum('withdrawals'),change:sum('change')}:null};
 }).filter(g=>g.covered>0);
 return {start,end,rows,groups};
};
export type PortfolioReport=NonNullable<ReturnType<typeof buildPortfolioPerformanceReport>>;
export function performanceReportHtml(r:PortfolioReport){
 const value=(x:string|number|null|undefined,currency:string)=>x==null?'Unavailable':esc(x)+' '+esc(currency);
 const stats=(p:NonNullable<PortfolioReport['rows'][number]['period']>)=>['opening','closing','contributions','withdrawals','change'].map(k=>'<td>'+value(p[k as 'opening'],p.currency)+'</td>').join('');
 return '<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Portfolio Performance Report</title><style>body{font:13px/1.45 system-ui;color:#172554;margin:24px}h1{font-size:28px;border-top:6px solid #2563eb;padding-top:12px}h2{font-size:18px}table{border-collapse:collapse;width:100%;margin:12px 0}td,th{padding:8px;border-bottom:1px solid #cbd5e1;text-align:left;overflow-wrap:anywhere}th{background:#dbeafe}tr{break-inside:avoid}.note{border-left:4px solid #d97706;background:#fffbeb;padding:12px}article{break-inside:avoid;border:1px solid #cbd5e1;border-radius:8px;padding:12px;margin:10px 0}@page{size:A4;margin:12mm}@media print{body{margin:0;print-color-adjust:exact;-webkit-print-color-adjust:exact}}</style></head><body><h1>Portfolio Performance Report</h1><p>'+esc(r.start)+' through '+esc(r.end)+' · Owner portfolios</p><p class="note">A period result needs independently recorded opening and closing snapshots with explicit cutoffs. Historic marks and partial coverage are not current values or annual returns. Recorded dividends are shown separately and not added to period return (to avoid double counting). No exchange-rate assumptions.</p><h2>Aggregate by currency</h2>'+ (r.groups.length?r.groups.map(g=>'<article><strong>'+esc(g.currency)+' · '+g.covered+' of '+g.total+' selected portfolios</strong><p>'+(g.totals?'Same-cutoff covered subset only: net investment gain/loss '+value(g.totals.change,g.currency)+' · opening '+value(g.totals.opening,g.currency)+' · closing '+value(g.totals.closing,g.currency):'Unavailable: cutoffs differ.')+'</p></article>').join(''):'<p>Unavailable (no complete period evidence).</p>')+'<h2>Portfolio details</h2>'+r.rows.map(p=>'<article><strong>'+esc(p.name)+'</strong><p>'+(p.latest?'Latest dated statement ≤ report end: '+esc(p.latest.as_of_date)+' · '+value(p.latest.total_value,p.latest.currency)+' · '+esc(p.latest.mark_source)+' · lifetime gain/loss '+value(p.latest.gain_loss,p.latest.currency):'No eligible dated broker statement.')+'</p>'+(p.period?'<table><thead><tr><th>Opening</th><th>Closing</th><th>Contributions</th><th>Withdrawals</th><th>Period gain/loss</th></tr></thead><tbody><tr>'+stats(p.period)+'</tr></tbody></table><p>Exact opening cutoff '+esc(p.period.openingCutoff)+' · closing '+esc(p.period.closingCutoff)+' · '+esc(p.period.source)+'</p>':'<p class="note">Period performance unavailable: exact boundary snapshots or cash-flow evidence missing.</p>')+'<p>Recorded capital ledger (not source-certified): '+(p.recordedCapital.length?p.recordedCapital.map(c=>value(c.contributions,c.currency)+' in / '+value(c.withdrawals,c.currency)+' out ('+c.count+' rows)').join(' · '):'Unavailable / no eligible rows')+'</p><p>Recorded net dividends: '+(p.dividends?value(p.dividends.net,p.dividends.currency)+' ('+p.dividends.count+' ledger rows; coverage unverified)':'Unavailable / no eligible rows')+'</p></article>').join('')+'<footer>Finova · Read-only historical evidence; no financial records changed.</footer></body></html>';
}

// Explicit downloadable CSV, separate from browser Print/Save as PDF. Protect spreadsheet formula cells.
export function performanceReportCsv(r:PortfolioReport){
 const safe=(v:unknown)=>{let x=String(v??'');if(/^[=+@\-\t\r]/.test(x)&&!/^[-+]?\d+(\.\d+)?$/.test(x))x="'"+x;return '"'+x.replace(/"/g,'""')+'"'};
 const fields=['Period start','Period end','Portfolio','Statement currency','Opening cutoff','Closing cutoff','Opening value','Closing value','Verified contributions','Verified withdrawals','Period gain/loss','Period source','Latest statement date','Latest statement value','Latest statement source','Recorded dividend currency','Recorded net dividends','Recorded dividend row count','Recorded capital ledger (not source-certified)'];
 return [fields,...r.rows.map(p=>[r.start,r.end,p.name,p.period?.currency,p.period?.openingCutoff,p.period?.closingCutoff,p.period?.opening,p.period?.closing,p.period?.contributions,p.period?.withdrawals,p.period?.change,p.period?.source,p.latest?.as_of_date,p.latest?.total_value,p.latest?.mark_source,p.dividends?.currency,p.dividends?.net,p.dividends?.count,p.recordedCapital.map(c=>c.currency+': '+c.contributions+' in / '+c.withdrawals+' out ('+c.count+' rows)').join('; ')])].map(row=>row.map(safe).join(',')).join('\r\n');
}
