import {countsAsExpenseForCashflowKpi,isInternalTransferTransaction,isArchivedOwnAccountTransfer} from './transactionFilters';
export type ActivityRow={id:string;date:string;amount_minor:string;type:string;category:string;budget_category:string|null;has_split:boolean;description:string|null};
export type SourceBankActivity={status:'verified_source_bank_activity';account_id:string;account_name:string;currency:'SAR';issuer_start:string;issuer_end:string;owner_cutoff:string;source_count:number;canonical_count:number;opening_minor:string;closing_minor:string;net_minor:string;rows:ActivityRow[];global_scope:false;financial_posting:false};
const int=(x:unknown):x is string=>typeof x==='string'&&/^-?(0|[1-9]\d*)$/.test(x);
export const validSourceDate=(x:unknown):x is string=>typeof x==='string'&&/^\d{4}-\d{2}-\d{2}$/.test(x)&&Number.isFinite(Date.parse(x+'T00:00:00Z'))&&new Date(x+'T00:00:00Z').toISOString().slice(0,10)===x;
const uuid=(x:unknown)=>typeof x==='string'&&/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(x);
function validRow(r:unknown):r is ActivityRow{if(!r||typeof r!=='object')return false;const x=r as ActivityRow;return uuid(x.id)&&validSourceDate(x.date)&&int(x.amount_minor)&&typeof x.type==='string'&&typeof x.category==='string'&&(x.budget_category===null||typeof x.budget_category==='string')&&typeof x.has_split==='boolean'&&(x.description===null||typeof x.description==='string');}
function validActivity(r:unknown):r is SourceBankActivity{if(!r||typeof r!=='object')return false;const x=r as SourceBankActivity;return x.status==='verified_source_bank_activity'&&x.currency==='SAR'&&x.global_scope===false&&x.financial_posting===false&&uuid(x.account_id)&&typeof x.account_name==='string'&&validSourceDate(x.issuer_start)&&validSourceDate(x.issuer_end)&&validSourceDate(x.owner_cutoff)&&x.issuer_start<=x.issuer_end&&x.issuer_end<=x.owner_cutoff&&Number.isSafeInteger(x.source_count)&&x.source_count>0&&Number.isSafeInteger(x.canonical_count)&&x.canonical_count>=x.source_count&&[x.opening_minor,x.closing_minor,x.net_minor].every(int)&&Array.isArray(x.rows)&&x.rows.length===x.canonical_count&&x.rows.every(y=>validRow(y)&&y.date>=x.issuer_start&&y.date<=x.owner_cutoff)&&new Set(x.rows.map(y=>y.id)).size===x.rows.length&&x.rows.reduce((a,b)=>a+BigInt(b.amount_minor),0n)===BigInt(x.net_minor)&&BigInt(x.opening_minor)+BigInt(x.net_minor)===BigInt(x.closing_minor);}
export function parseVerifiedBankActivity(raw:unknown):SourceBankActivity[]{if(!Array.isArray(raw))throw Error('Source response unavailable');const rows=raw.filter(validActivity);if(rows.length!==raw.length||new Set(rows.map(r=>r.account_id)).size!==rows.length)throw Error('Source response inconsistent');return rows;}
export const moneyMinor=(v:bigint)=>{const a=v<0n?-v:v;return (v<0n?'−':'')+(a/100n).toLocaleString('en-US')+'.'+(a%100n).toString().padStart(2,'0')+' SAR';};
/** Display only, exact arithmetic; does not change the input totals. */
export function sourceBarWidth(value:bigint,max:bigint):string{if(max<=0n||value<0n)return '0%';const bounded=value>max?max:value;const n=(bounded*1_000_000n)/max;return (n/10000n)+'.'+(n%10000n).toString().padStart(4,'0')+'%';}
export type PeriodActivity={start:string;end:string;coveredStart:string|null;coveredEnd:string|null;coverage:'full'|'partial'|'unavailable';rows:ActivityRow[];inflow:bigint;outflow:bigint;net:bigint;transferOut:bigint;classifiedOut:bigint;otherOut:bigint;categories:Array<{name:string;minor:bigint;rowIds:string[]}>};
export function activityForPeriod(s:SourceBankActivity,start:string,end:string):PeriodActivity{
 if(!validSourceDate(start)||!validSourceDate(end)||start>end)throw Error('Invalid date range');
 const a=start>s.issuer_start?start:s.issuer_start,b=end<s.owner_cutoff?end:s.owner_cutoff;
 const base={start,end,coveredStart:null,coveredEnd:null,coverage:'unavailable' as const,rows:[],inflow:0n,outflow:0n,net:0n,transferOut:0n,classifiedOut:0n,otherOut:0n,categories:[]};
 if(a>b)return base;
 let inflow=0n,outflow=0n,transferOut=0n,classifiedOut=0n,otherOut=0n;
 const rows=s.rows.filter(r=>r.date>=a&&r.date<=b).sort((x,y)=>x.date.localeCompare(y.date)||x.id.localeCompare(y.id));
 const groups=new Map<string,{name:string;minor:bigint;rowIds:string[]}>();
 for(const r of rows){const n=BigInt(r.amount_minor);if(n>=0n){inflow+=n;continue;}const m=-n;outflow+=m;
 if(isInternalTransferTransaction(r)||isArchivedOwnAccountTransfer(r)||r.type==='debt_payment'){transferOut+=m;continue;}
 const category=r.budget_category?.trim();if(countsAsExpenseForCashflowKpi(r)&&category&&!r.has_split){classifiedOut+=m;const v=groups.get(category)??{name:category,minor:0n,rowIds:[]};v.minor+=m;v.rowIds.push(r.id);groups.set(category,v);}else otherOut+=m;
 }
 return {start,end,coveredStart:a,coveredEnd:b,coverage:a===start&&b===end?'full':'partial',rows,inflow,outflow,net:inflow-outflow,transferOut,classifiedOut,otherOut,categories:[...groups.values()].sort((x,y)=>x.minor>y.minor?-1:x.minor<y.minor?1:x.name.localeCompare(y.name))};
}
export function calendarSourceMonth(year:number,month:number):{start:string;end:string}{
 if(!Number.isInteger(year)||year<1900||year>2200||!Number.isInteger(month)||month<1||month>12)throw Error('Invalid period');
 const str=(n:number)=>String(n).padStart(2,'0');return {start:year+'-'+str(month)+'-01',end:year+'-'+str(month)+'-'+str(new Date(Date.UTC(year,month,0)).getUTCDate())};
}
export function sourceYearPeriods(s:SourceBankActivity,year:number){return Array.from({length:12},(_,i)=>{const {start,end}=calendarSourceMonth(year,i+1);return activityForPeriod(s,start,end);});}
