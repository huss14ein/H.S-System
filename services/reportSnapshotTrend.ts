import Decimal from 'decimal.js';
import type {NetWorthSnapshot} from './netWorthSnapshot';
export type ReportSnapshotPoint={at:string;netWorthSar:number};
export function reportObservedSnapshotTrend(snapshots:readonly NetWorthSnapshot[],start:string,end:string):{points:ReportSnapshotPoint[];source:'owner-recorded-device'|'unavailable';deltaSar:number|null}{
 const startMs=Date.parse(start+'T00:00:00Z'),endMs=Date.parse(end+'T23:59:59.999Z');
 if(!Number.isFinite(startMs)||!Number.isFinite(endMs)||startMs>endMs)return {points:[],source:'unavailable',deltaSar:null};
 const groups=new Map<string,NetWorthSnapshot[]>();
 for(const s of snapshots){
  const t=Date.parse(s.at);if(!Number.isFinite(t)||t<startMs||t>endMs||typeof s.netWorth!=='number'||!Number.isFinite(s.netWorth))continue;
  const day=s.at.slice(0,10);if(!/^\d{4}-\d{2}-\d{2}$/.test(day)||!Number.isFinite(Date.parse(day+'T00:00:00Z'))||new Date(day+'T00:00:00Z').toISOString().slice(0,10)!==day)continue;const previous=groups.get(day)??[];previous.push(s);groups.set(day,previous);
 }
 const points:ReportSnapshotPoint[]=[];
 for(const [at,rows] of groups){
  const latest=Math.max(...rows.map(r=>Date.parse(r.at))),last=rows.filter(r=>Date.parse(r.at)===latest);
  if(new Set(last.map(r=>r.netWorth)).size!==1)continue;
  points.push({at,netWorthSar:last[0].netWorth});
 }
 points.sort((a,b)=>a.at.localeCompare(b.at));
 return {points,source:points.length?'owner-recorded-device':'unavailable',deltaSar:points.length>=2?new Decimal(points[points.length-1].netWorthSar.toString()).sub(points[0].netWorthSar.toString()).toNumber():null};
}
