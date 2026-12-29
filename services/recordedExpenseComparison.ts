import type {FinancialData} from '../types';
import {scanRecordedNativeMovements,type RecordedNativeMovement} from './recordedNativePeriodReport';
const DAY=86400000;
const valid=(v:string)=>/^\d{4}-\d{2}-\d{2}$/.test(v)&&Number.isFinite(Date.parse(v+'T00:00:00Z'))&&new Date(v+'T00:00:00Z').toISOString().slice(0,10)===v;
const day=(v:string)=>Date.parse(v+'T00:00:00Z');
const iso=(n:number)=>new Date(n).toISOString().slice(0,10);
export type ComparisonRange={from:string;to:string;previousFrom:string;previousTo:string};
export function comparableExpenseRange(from:string,to:string,today:string):ComparisonRange|null{
 if(!valid(from)||!valid(to)||!valid(today)||from>to||to>=today)return null;
 const n=(day(to)-day(from))/DAY+1;if(n<1||n>366)return null;
 return {from,to,previousFrom:iso(day(from)-n*DAY),previousTo:iso(day(from)-DAY)};
}
export function completedDaysRange(today:string,n:number):ComparisonRange|null{if(!valid(today)||!Number.isInteger(n)||n<1||n>366)return null;return comparableExpenseRange(iso(day(today)-n*DAY),iso(day(today)-DAY),today);}
export const minorText=(n:bigint)=>{let s=n<0n?'-':'',a=n<0n?-n:n;return s+a/100n+'.'+String(a%100n).padStart(2,'0');};
export const signedMinorText=(n:bigint)=>(n>0n?'+':'')+minorText(n);
function percentage(delta:bigint,base:bigint){if(base<=0n)return null;const a=delta<0n?-delta:delta,p=(a*10000n*2n+base)/(base*2n);return (delta<0n?'-':delta>0n?'+':'')+p/100n+'.'+String(p%100n).padStart(2,'0')+'%';}
export type ComparisonRow={category:string;previous:bigint;current:bigint;delta:bigint;previousRows:RecordedNativeMovement[];currentRows:RecordedNativeMovement[];rate:string|null;};
export type ComparisonGroup={currency:'SAR'|'USD';basis:'cash_account'|'card_liability';previous:bigint;current:bigint;delta:bigint;rows:ComparisonRow[]};
export function buildRecordedExpenseComparison(data:FinancialData,owner:string,range:ComparisonRange,today:string){
 const canonical=comparableExpenseRange(range.from,range.to,today);
 if(!canonical||canonical.previousFrom!==range.previousFrom||canonical.previousTo!==range.previousTo)return null;
 const prev=scanRecordedNativeMovements(data,owner,range.previousFrom,range.previousTo),now=scanRecordedNativeMovements(data,owner,range.from,range.to);
 if(!prev||!now)return null;
 const map=new Map<string,ComparisonGroup>();
 for(const [side,entries] of [['previous',prev.movements],['current',now.movements]] as const)for(const t of entries){
  if(t.kind!=='recorded_expense'||t.minor>=0n)continue;
  const key=t.currency+'|'+t.basis;
  const g=map.get(key)??{currency:t.currency,basis:t.basis,previous:0n,current:0n,delta:0n,rows:[]};
  let row=g.rows.find(r=>r.category===t.category);
  if(!row){row={category:t.category,previous:0n,current:0n,delta:0n,previousRows:[],currentRows:[],rate:null};g.rows.push(row);}
  row[side]-=t.minor;g[side]-=t.minor;row[side==='previous'?'previousRows':'currentRows'].push(t);map.set(key,g);
 }
 for(const g of map.values()){
  g.delta=g.current-g.previous;
  for(const r of g.rows){r.delta=r.current-r.previous;r.rate=percentage(r.delta,r.previous);r.previousRows.sort((a,b)=>b.date.localeCompare(a.date)||a.id.localeCompare(b.id));r.currentRows.sort((a,b)=>b.date.localeCompare(a.date)||a.id.localeCompare(b.id));}
  g.rows.sort((a,b)=>{const x=a.delta<0n?-a.delta:a.delta,y=b.delta<0n?-b.delta:b.delta;return x===y?a.category.localeCompare(b.category):x>y?-1:1;});
 }
 return {range,groups:[...map.values()].sort((a,b)=>(a.currency+a.basis).localeCompare(b.currency+b.basis)),previousHeld:prev.held,currentHeld:now.held,completeAggregate:false as const};
}
const esc=(s:unknown)=>String(s??'N/A').replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;').replace(/"/g,'&quot;');
export function recordedExpenseComparisonHtml(r:NonNullable<ReturnType<typeof buildRecordedExpenseComparison>>){
 const groups=r.groups.map(g=>`<section><h2>${esc(g.currency)} · ${g.basis==='cash_account'?'Cash accounts':'Card liabilities'}</h2><div class="cards"><div>Previous recorded debits<strong>${minorText(g.previous)}</strong></div><div>Current recorded debits<strong>${minorText(g.current)}</strong></div><div>Observed change<strong>${signedMinorText(g.delta)}</strong></div></div><table><thead><tr><th>Category</th><th>Previous</th><th>Current</th><th>Change</th><th>Change %</th></tr></thead><tbody>${g.rows.map(a=>`<tr><td>${esc(a.category)}</td><td>${minorText(a.previous)}</td><td>${minorText(a.current)}</td><td>${signedMinorText(a.delta)}</td><td>${esc(a.rate)}</td></tr>`).join('')}</tbody></table></section>`).join('');
 return `<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Finova | What Changed?</title><style>body{font:14px/1.5 system-ui,sans-serif;color:#172554;margin:24px auto;padding:0 20px;max-width:960px}*{box-sizing:border-box}header{border-top:5px solid #2563eb;border-bottom:1px solid #cbd5e1;padding:14px 0}h1{font-size:26px;margin:4px 0}h2{break-after:avoid;font-size:17px}small{letter-spacing:.09em;text-transform:uppercase;color:#1d4ed8}p{margin:8px 0}.note{border-left:4px solid #d97706;background:#fffbeb;padding:10px;margin:12px 0}.cards{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:8px;margin:8px 0}.cards div{border:1px solid #cbd5e1;border-radius:8px;padding:8px;font-size:11px;break-inside:avoid}.cards strong{display:block;font-size:17px;font-variant-numeric:tabular-nums;overflow-wrap:anywhere}table{width:100%;table-layout:fixed;border-collapse:collapse;font-size:11px;margin:10px 0}th,td{border-bottom:1px solid #cbd5e1;padding:7px 6px;text-align:right;overflow-wrap:anywhere;font-variant-numeric:tabular-nums}th:first-child,td:first-child{text-align:left;width:34%}thead{background:#eaf2ff;display:table-header-group}tr{break-inside:avoid}section{break-inside:auto}@page{size:A4;margin:12mm}@media print{body{margin:0;padding:0;max-width:none;-webkit-print-color-adjust:exact;print-color-adjust:exact}.cards{break-inside:avoid}}</style></head><body><header><small>Finova · Recorded expense comparison</small><h1>What Changed?</h1><p>Current: ${esc(r.range.from)} – ${esc(r.range.to)} · Previous: ${esc(r.range.previousFrom)} – ${esc(r.range.previousTo)}</p></header><div class="note"><strong>Recorded evidence only.</strong> No statement completeness or net spending certification. No currency conversion or combined cash/card total. Missing rows do not prove no spending. Held/review: previous ${r.previousHeld}, current ${r.currentHeld}.</div>${groups||'<p>No eligible recorded debits in these windows.</p>'}<p>Finova · Comparison of recorded expense movements, not a certified financial statement.</p></body></html>`;
}
