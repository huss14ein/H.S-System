import type { FinancialData } from '../types';
import {bookedMinorUnits} from './transactionBudgetAllocations';
import {countsAsExpenseForCashflowKpi,countsAsIncomeForCashflowKpi,isInternalTransferTransaction} from './transactionFilters';
import {buildExceptionalCashflowBridge,exceptionalCashKindLabel} from './exceptionalCashflowBridge';

const validDate=(s:string)=>/^\d{4}-\d{2}-\d{2}$/.test(s)&&Number.isFinite(Date.parse(s+'T00:00:00Z'))&&new Date(s+'T00:00:00Z').toISOString().slice(0,10)===s;
const minorText=(n:bigint)=>{const a=n<0n?-n:n;return (n<0n?'-':'')+a/100n+'.'+String(a%100n).padStart(2,'0');};
export type NativeLine={currency:'SAR'|'USD';basis:'cash_account'|'card_liability';category:string;kind:'recorded_income'|'recorded_expense'|'internal_transfer'|'other_neutral_or_held';credit:string;debit:string;count:number};
export type NativePeriodReport={scope:'recorded approved owner ledger movements, not reconciled aggregate';start:string;end:string;lines:NativeLine[];held:number;excluded:number;completeAggregate:false;combinedNetWorth:null;annualHeadroom:null;investmentRoi:null;exceptional:ReturnType<typeof buildExceptionalCashflowBridge>};
export type RecordedNativeMovement={id:string;date:string;accountId:string;accountName:string;description:string;currency:NativeLine['currency'];basis:NativeLine['basis'];category:string;kind:NativeLine['kind'];minor:bigint};
export function scanRecordedNativeMovements(data:FinancialData,owner:string,start:string,end:string){
 if(!owner||!validDate(start)||!validDate(end)||start>end)return null;
 const result:{movements:RecordedNativeMovement[];held:number;excluded:number}={movements:[],held:0,excluded:0};
 const accounts=new Map((data.accounts??[]).map(a=>[a.id,a])),txs=data.transactions??[],counts=new Map<string,number>(),accountCounts=new Map<string,number>();
 for(const a of data.accounts??[])accountCounts.set(a.id,(accountCounts.get(a.id)??0)+1);
 for(const t of txs)counts.set(t.id,(counts.get(t.id)??0)+1);
 for(const t of txs){
  const ownerId=(t as {user_id?:string}).user_id;
  const a=accounts.get(t.accountId),aOwner=(a as {user_id?:string}|undefined)?.user_id;
  if(ownerId&&ownerId!==owner||aOwner&&aOwner!==owner||a?.owner){result.excluded++;continue;}
  const date=String(t.date??'').slice(0,10);
  if(!validDate(date)){result.held++;continue;}if(date<start||date>end)continue;
  if(t.status==='Rejected'){result.excluded++;continue;}
  if(!a||accountCounts.get(a.id)!==1||ownerId!==owner||aOwner!==owner||!t.id||counts.get(t.id)!==1||t.status!=='Approved'){result.held++;continue;}
  if(a.type!=='Credit'&&!['Checking','Savings','Cash'].includes(a.type)){result.excluded++;continue;}
  const currency=a.currency,explicitCurrency=(t as {currency?:string}).currency;
  const n=bookedMinorUnits(t.amount);
  if((currency!=='SAR'&&currency!=='USD')||n==null||(explicitCurrency&&explicitCurrency!==currency)){result.held++;continue;}
  if(n===0)continue;
  const linkedReceipt=data.originalRefundAttributions?.some(f=>f.receipt_id===t.id);
  const kind:NativeLine['kind']=isInternalTransferTransaction(t)?'internal_transfer':linkedReceipt?'other_neutral_or_held':n>0&&countsAsIncomeForCashflowKpi(t)?'recorded_income':n<0&&countsAsExpenseForCashflowKpi(t)?'recorded_expense':'other_neutral_or_held';
  const category=String(t.category||'Unclassified');
  const basis=a.type==='Credit'?'card_liability':'cash_account';
  result.movements.push({id:t.id,date,accountId:a.id,accountName:a.name,description:String(t.description??''),currency,basis,category,kind,minor:BigInt(n)});
 }
 return result;
}
export function buildRecordedNativePeriodReport(data:FinancialData,owner:string,start:string,end:string):NativePeriodReport|null{
 const scan=scanRecordedNativeMovements(data,owner,start,end);if(!scan)return null;
 const result:NativePeriodReport={scope:'recorded approved owner ledger movements, not reconciled aggregate',start,end,lines:[],held:scan.held,excluded:scan.excluded,completeAggregate:false,combinedNetWorth:null,annualHeadroom:null,investmentRoi:null,exceptional:buildExceptionalCashflowBridge(data.transactions??[],data.accounts??[],owner,start,end,data.originalRefundAttributions)};
 const groups=new Map<string,{currency:NativeLine['currency'];basis:NativeLine['basis'];category:string;kind:NativeLine['kind'];credit:bigint;debit:bigint;count:number}>();
 for(const t of scan.movements){
  const {currency,basis,category,kind,minor:n}=t;
  const key=JSON.stringify([currency,basis,category,kind]),g=groups.get(key)??{currency,basis,category,kind,credit:0n,debit:0n,count:0};
  if(n>0n)g.credit+=n;else g.debit-=n;g.count++;groups.set(key,g);
 }
 result.lines=[...groups.values()].map(g=>({...g,credit:minorText(g.credit),debit:minorText(g.debit)})).sort((a,b)=>JSON.stringify([a.currency,a.basis,a.kind,a.category]).localeCompare(JSON.stringify([b.currency,b.basis,b.kind,b.category])));
 return result;
}
const esc=(s:unknown)=>String(s??'N/A').replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;').replace(/"/g,'&quot;');
export const nativePurposePresentation:Record<NativeLine['kind'],{label:string;tone:string;symbol:string}>={
 recorded_income:{label:'Recorded income',tone:'income',symbol:'+'},
 recorded_expense:{label:'Recorded expense',tone:'expense',symbol:'−'},
 internal_transfer:{label:'Internal transfer',tone:'transfer',symbol:'↔'},
 other_neutral_or_held:{label:'Neutral / held purpose',tone:'neutral',symbol:'•'},
};
export type NativeEvidenceFilter={scope:string;kind:string;search:string;sort:'category'|'debit'|'credit'};
export function nativeEvidenceView(r:NativePeriodReport,filter:NativeEvidenceFilter){
 const amount=(v:string)=>BigInt(v.replace('.',''));
 const visible=r.lines.filter(l=>(filter.scope==='all'||l.currency+'|'+l.basis===filter.scope)&&(filter.kind==='all'||filter.kind===l.kind)&&(!filter.search.trim()||l.category.toLowerCase().includes(filter.search.trim().toLowerCase())));
 return [...visible].sort((a,b)=>{
  if(filter.sort!=='category'){const x=amount(a[filter.sort]),y=amount(b[filter.sort]);if(x!==y)return x>y?-1:1;}
  return a.category.localeCompare(b.category)||a.kind.localeCompare(b.kind);
 });
}
export function nativeReportGroups(r:NativePeriodReport){
 const map=new Map<string,{currency:NativeLine['currency'];basis:NativeLine['basis'];lines:NativeLine[];count:number;credit:bigint;debit:bigint}>();
 for(const l of r.lines){const key=l.currency+'|'+l.basis;const group=map.get(key)??{currency:l.currency,basis:l.basis,lines:[],count:0,credit:0n,debit:0n};group.lines.push(l);group.count+=l.count;group.credit+=BigInt(l.credit.replace('.',''));group.debit+=BigInt(l.debit.replace('.',''));map.set(key,group);}
 return [...map.values()].map(g=>({...g,creditTotal:minorText(g.credit),debitTotal:minorText(g.debit)}));
}
export const nativeBasisLabel=(basis:NativeLine['basis'])=>basis==='cash_account'?'Cash account':'Card liability';
export function nativePeriodReportHtml(r:NativePeriodReport,filter?:NativeEvidenceFilter):string{
 const visible=filter?nativeEvidenceView(r,filter):r.lines;const groups=nativeReportGroups({...r,lines:visible});
 const groupHtml=groups.map(g=>`<section><h2><span class="currency">${esc(g.currency)}</span> ${esc(nativeBasisLabel(g.basis))} <small>${g.count} recorded occurrences</small></h2><p class="muted">Recorded credits ${esc(g.creditTotal)} · recorded debits ${esc(g.debitTotal)} ${esc(g.currency)}; not balance.</p><table><thead><tr><th>Recorded category</th><th>Purpose</th><th class="amount">Credit (${esc(g.currency)})</th><th class="amount">Debit (${esc(g.currency)})</th><th class="amount">Count</th></tr></thead><tbody>${g.lines.map(l=>`<tr><td>${esc(l.category)}</td><td><span class="pill ${nativePurposePresentation[l.kind].tone}">${esc(nativePurposePresentation[l.kind].label)}</span></td><td class="amount">${esc(l.credit)}</td><td class="amount">${esc(l.debit)}</td><td class="amount">${l.count}</td></tr>`).join('')}</tbody></table></section>`).join('');
 return `<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Native recorded ledger evidence</title><style>
 :root{color-scheme:light}*{box-sizing:border-box}body{font:14px/1.5 system-ui,sans-serif;margin:24px auto;max-width:980px;padding:0 24px;color:#172554;background:#fff}h1{font-size:26px;line-height:1.15;letter-spacing:-.04em;margin:4px 0 10px}h2{font-size:16px;margin:18px 0 8px;break-after:avoid}h2 small{font-size:11px;font-weight:500;color:#475569}header{border-top:5px solid #2563eb;border-bottom:1px solid #dbeafe;padding:18px 0 12px}.eyebrow{font-size:10px;letter-spacing:.14em;font-weight:800;text-transform:uppercase;color:#1d4ed8}.period{font-size:13px;color:#475569}.summary{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:10px;margin:14px 0}.metric{background:#eff6ff;border:1px solid #bfdbfe;border-top:3px solid #2563eb;border-radius:10px;padding:10px;break-inside:avoid}.metric.held{background:#fffbeb;border-color:#fde68a;border-top-color:#b45309}.metric.excluded{background:#f8fafc;border-color:#cbd5e1;border-top-color:#64748b}.metric strong{font-size:23px;display:block;line-height:1.2;font-variant-numeric:tabular-nums}.note{background:#fffbeb;border-left:4px solid #d97706;padding:10px 12px;margin:12px 0;border-radius:6px;font-size:12px}.currency{font-size:11px;display:inline-block;color:#1d4ed8;background:#dbeafe;padding:3px 8px;border-radius:6px;vertical-align:middle}.pill{display:inline-block;font-size:11px;font-weight:600;border-radius:5px;padding:3px 6px}.income{background:#dcfce7;color:#166534}.expense{background:#ffe4e6;color:#9f1239}.transfer{background:#dbeafe;color:#1e40af}.neutral{background:#fef3c7;color:#92400e}table{width:100%;border-collapse:collapse;table-layout:fixed;font-size:12px;margin-bottom:15px}th,td{padding:7px 6px;text-align:left;overflow-wrap:anywhere;border-bottom:1px solid #e2e8f0;vertical-align:top}th{background:#eaf2ff;color:#1e3a8a;font-size:10px;text-transform:uppercase;letter-spacing:.02em}tr:nth-child(even){background:#f8fafc}thead{display:table-header-group}tr{break-inside:avoid}.amount{text-align:right;font-variant-numeric:tabular-nums}.muted{color:#475569;font-size:12px}.footer{border-top:1px solid #cbd5e1;padding-top:10px;margin-top:24px}section{break-before:auto} @page{size:A4;margin:12mm}@media print{body{margin:0;padding:0;max-width:none;-webkit-print-color-adjust:exact;print-color-adjust:exact}header{break-inside:avoid}.summary{break-inside:avoid}} @media screen and (max-width:480px){body{padding:0 10px}.summary{gap:5px}.metric{padding:6px}.metric strong{font-size:18px}th,td{padding:4px 3px;font-size:10px}.pill{font-size:9px}}
 </style></head><body><header><div class="eyebrow">FINOVA · FINANCIAL REPORTS</div><h1>Native recorded ledger evidence</h1><div class="period">${esc(r.start)} through ${esc(r.end)}</div></header>
 <div class="summary"><div class="metric"><strong>${visible.reduce((n,l)=>n+l.count,0)}</strong>Recorded occurrences</div><div class="metric held"><strong>${r.held}</strong>Held / unresolved</div><div class="metric excluded"><strong>${r.excluded}</strong>Excluded</div></div>
 <div class="note"><strong>Evidence scope only.</strong> Recorded approved owner account movements only. Not a reconciled aggregate, final expense total or annual budget. Combined net worth, annual headroom and investment ROI: N/A. Cash and card liability, native currencies, and internal/neutral events are separate.${filter?' Filtered view: '+esc(filter.scope)+' · '+esc(filter.kind)+' · category search: '+esc(filter.search||'all')+'. Held/excluded counts reflect the full requested window, not the selected rows. Exceptional detail omitted in filtered views.':''}</div>
 ${groupHtml||'<p class="muted">No eligible recorded movements in this window.</p>'}
 ${filter?'':`<section><h2>Exceptional posted-date detail (subset, not additional)</h2><p class="muted">Held: ${r.exceptional.held}</p><table><thead><tr><th>Currency</th><th>Basis</th><th>Purpose</th><th class="amount">Credits</th><th class="amount">Debits</th><th class="amount">Count</th></tr></thead><tbody>${r.exceptional.lines.map(l=>'<tr>'+[l.currency,nativeBasisLabel(l.effect),exceptionalCashKindLabel[l.kind],l.credits,l.debits,l.count].map((v,i)=>(i>=3?'<td class="amount">':'<td>')+esc(v)+'</td>').join('')+'</tr>').join('')}</tbody></table></section>`}
 <footer class="footer muted">Finova · Recorded evidence, not a certified financial statement.</footer></body></html>`;
}
