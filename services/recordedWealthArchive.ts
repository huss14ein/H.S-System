export type WealthArchivePeriod='1D'|'1W'|'1M'|'3M'|'6M'|'YTD'|'1Y'|'ALL'|'CUSTOM';
type R=Record<string,unknown>;
export type WealthObservation={day:string;capturedAt:string;netWorth:bigint|null;investments:bigint|null;bucketSchema:number|null;revision:number|null};
export function validArchiveDay(x:unknown):x is string {if(typeof x!=='string'||!/^\d{4}-\d{2}-\d{2}$/.test(x))return false;const d=new Date(x+'T00:00:00Z');return Number.isFinite(d.getTime())&&d.toISOString().slice(0,10)===x;}
export function archiveMinor(x:unknown):bigint|null{
 const s=typeof x==='string'?x:typeof x==='number'&&Number.isFinite(x)?String(x):'';
 if(!/^-?\d{1,14}(?:\.\d{1,2}0*|\.0+)?$/.test(s))return null;
 const sign=s.startsWith('-')?-1n:1n,[a,b='']=s.replace('-','').split('.');
 const minor=sign*(BigInt(a)*100n+BigInt((b+'00').slice(0,2)));
 return typeof x==='number'&&(minor>BigInt(Number.MAX_SAFE_INTEGER)||minor<-BigInt(Number.MAX_SAFE_INTEGER))?null:minor;
}
function convert(r:R,revision:number|null):WealthObservation{
 const b=r.buckets&&typeof r.buckets==='object'&&!Array.isArray(r.buckets)?r.buckets as R:null;
 const schema=b&&[1,2].includes(Number(b._schema))?Number(b._schema):null;
 return {day:String(r.snapshot_day),capturedAt:typeof r.captured_at==='string'&&Number.isFinite(Date.parse(r.captured_at))?r.captured_at:'Unavailable',netWorth:archiveMinor(r.net_worth),investments:b?archiveMinor(b.investments):null,bucketSchema:schema,revision};
}
export function mergeArchiveObservations(owner:string,rows:R[],revisions:R[]){
 const decisions=new Map<string,WealthObservation>(),ambiguous=new Set<string>();
 for(const row of rows){if(row.user_id!==owner||!validArchiveDay(row.snapshot_day))continue;const day=row.snapshot_day;if(decisions.has(day)){decisions.delete(day);ambiguous.add(day);}else if(!ambiguous.has(day))decisions.set(day,convert(row,null));}
 const grouped=new Map<string,R[]>();
 for(const row of revisions){if(row.user_id!==owner||!validArchiveDay(row.snapshot_day))continue;const day=row.snapshot_day;grouped.set(day,[...(grouped.get(day)??[]),row]);}
 for(const [day,rs] of grouped){
  if(rs.some(r=>!Number.isSafeInteger(Number(r.revision))||Number(r.revision)<1)){decisions.delete(day);ambiguous.add(day);continue;}
  const max=Math.max(...rs.map(r=>Number(r.revision))),latest=rs.filter(r=>Number(r.revision)===max);
  if(latest.length!==1){decisions.delete(day);ambiguous.add(day);continue;}
  ambiguous.delete(day);decisions.set(day,convert(latest[0],max));
 }
 return {observations:[...decisions.values()].sort((a,b)=>a.day.localeCompare(b.day)),ambiguousDays:[...ambiguous].sort()};
}
const date=(s:string)=>new Date(s+'T00:00:00Z');
const iso=(d:Date)=>d.toISOString().slice(0,10);
function monthsBack(to:string,months:number){const d=date(to),day=d.getUTCDate();d.setUTCDate(1);d.setUTCMonth(d.getUTCMonth()-months);const last=new Date(Date.UTC(d.getUTCFullYear(),d.getUTCMonth()+1,0)).getUTCDate();d.setUTCDate(Math.min(day,last));return iso(d);}
export function archiveWindow(period:WealthArchivePeriod,today:string,customStart:string,customEnd:string):{start:string|null;end:string}|null{
 if(!validArchiveDay(today))return null;
 if(period==='CUSTOM'){return validArchiveDay(customStart)&&validArchiveDay(customEnd)&&customStart<=customEnd&&customEnd<=today?{start:customStart,end:customEnd}:null;}
 if(period==='ALL')return {start:null,end:today};
 if(period==='YTD')return {start:today.slice(0,4)+'-01-01',end:today};
 if(period==='1D'||period==='1W'){const d=date(today);d.setUTCDate(d.getUTCDate()-(period==='1D'?1:7));return {start:iso(d),end:today};}
 return {start:monthsBack(today,period==='1M'?1:period==='3M'?3:period==='6M'?6:12),end:today};
}
export const daysBetween=(a:string,b:string)=>Math.round((date(b).getTime()-date(a).getTime())/86400000);
export function archiveSeries(observations:WealthObservation[],window:{start:string|null;end:string},metric:'netWorth'|'investments'){
 const rows=observations.filter(p=>(window.start===null||p.day>=window.start)&&p.day<=window.end),points=rows.filter(p=>p[metric]!==null);
 const first=points[0],last=points[points.length-1],sameSchema=metric==='netWorth'||(first&&last&&first.bucketSchema!==null&&first.bucketSchema===last.bucketSchema&&points.every(p=>p.bucketSchema===first.bucketSchema));
 const delta=first&&last&&first.day!==last.day&&sameSchema?last[metric]!-first[metric]!:null;
 const start=window.start??first?.day??null,fullWindow=!!first&&!!last&&first.day===start&&last.day===window.end;
 const gaps=start===null?null:Math.max(0,daysBetween(start,window.end)+1-points.length);
 const changeBps=delta!==null&&first&&first[metric]!>0n?((delta<0n?-delta:delta)*10000n+first[metric]!/2n)/first[metric]!*(delta<0n?-1n:1n):null;
 return {rows,points,delta,changeBps,first:first??null,last:last??null,fullWindow,gaps,start,comparable:!!sameSchema};
}
