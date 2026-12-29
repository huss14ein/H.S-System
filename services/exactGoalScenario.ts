/** What-if only: one explicit monthly pool, no observed cash, no forecast return. */
import {validCashDate} from './sourceCashflowScenario';
export type GoalProjectionInput={id:string;name:string;targetMinor:string;openingMinor:string;deadline:string;priority:'High'|'Medium'|'Low';paused:boolean;protected:boolean};
export type GoalProgress={id:string;projectedMinor:bigint;allocatedMinor:bigint;atDeadlineMinor:bigint|null;shortfallAtDeadlineMinor:bigint|null;attainedDate:string|null;};
const MINOR=/^(0|[1-9][0-9]{0,19})$/;
const amount=(s:string)=>{if(!MINOR.test(s))throw Error('Exact scenario minor units required');return BigInt(s)};
const rank={High:0,Medium:1,Low:2};
function dueDate(start:string,n:number){const [y,m,d]=start.split('-').map(Number);const date=new Date(Date.UTC(y!,m!-1+n,1)),max=new Date(Date.UTC(date.getUTCFullYear(),date.getUTCMonth()+1,0)).getUTCDate();date.setUTCDate(Math.min(d!,max));return date.toISOString().slice(0,10);}
export function projectGoalScenario({start,months,monthlyMinor,houseFloorMinor,emergencyId,goals}:{start:string;months:number;monthlyMinor:string;houseFloorMinor:string|null;emergencyId:string|null;goals:GoalProjectionInput[]}){
 if(!validCashDate(start)||!Number.isInteger(months)||months<1||months>120||!goals.length||new Set(goals.map(g=>g.id)).size!==goals.length||goals.filter(g=>g.protected).length>1||emergencyId!==null&&!goals.some(g=>g.id===emergencyId&&!g.protected))throw Error('Explicit valid scenario date, horizon and unique goals required');
 const budget=amount(monthlyMinor),floor=houseFloorMinor===null?null:amount(houseFloorMinor);if(goals.some(g=>g.protected)&&floor===null)throw Error('Existing protected goal requires a known floor');
 const ordered=[...goals].sort((a,b)=>rank[a.priority]-rank[b.priority]||a.deadline.localeCompare(b.deadline)||a.id.localeCompare(b.id));const state=new Map<string,GoalProgress>(),opening=new Map<string,bigint>(),targets=new Map<string,bigint>();for(const g of goals){if(!g.id||!validCashDate(g.deadline)||!['High','Medium','Low'].includes(g.priority)||g.protected&&g.paused||g.id===emergencyId&&g.paused)throw Error('Invalid goal or paused protected/emergency reserve');const t=amount(g.targetMinor),o=amount(g.openingMinor);if(t<=0n)throw Error('Positive exact target required');targets.set(g.id,t);opening.set(g.id,o);state.set(g.id,{id:g.id,projectedMinor:o,allocatedMinor:0n,atDeadlineMinor:null,shortfallAtDeadlineMinor:null,attainedDate:o>=t?start:null});}
 const rows:{date:string;allocations:{id:string;minor:bigint}[];unallocatedMinor:bigint;protectedFloorShortfallMinor:bigint}[]=[];
 for(let m=0;m<months;m++){const date=dueDate(start,m);let remaining=budget;const alloc=new Map<string,bigint>();let protectionShortfall=0n;
 for(const g of goals){const s=state.get(g.id)!;if(s.atDeadlineMinor===null&&g.deadline>=start&&g.deadline<date)s.atDeadlineMinor=s.projectedMinor;}
 const give=(g:GoalProjectionInput,cap:bigint)=>{if(g.paused)return 0n;const s=state.get(g.id)!,t=targets.get(g.id)!,gap=t>s.projectedMinor?t-s.projectedMinor:0n;const n=[gap,cap,remaining].reduce((a,b)=>a<b?a:b);if(n>0n){s.projectedMinor+=n;s.allocatedMinor+=n;remaining-=n;alloc.set(g.id,(alloc.get(g.id)??0n)+n);if(s.attainedDate===null&&s.projectedMinor>=t)s.attainedDate=date;}return n;};
 const protectedGoal=goals.find(g=>g.protected);if(protectedGoal&&floor!==null){const s=state.get(protectedGoal.id)!,gap=targets.get(protectedGoal.id)!-s.projectedMinor,needed=gap>0n?(gap<floor?gap:floor):0n;protectionShortfall=needed-give(protectedGoal,needed);}
 const emergency=goals.find(g=>g.id===emergencyId);if(emergency&&protectionShortfall===0n)give(emergency,remaining);
 if(protectionShortfall===0n)for(const g of ordered)give(g,remaining);
 for(const g of goals){const s=state.get(g.id)!;if(g.deadline===date)s.atDeadlineMinor=s.projectedMinor;}
 rows.push({date,allocations:[...alloc].map(([id,minor])=>({id,minor})),unallocatedMinor:remaining,protectedFloorShortfallMinor:protectionShortfall});
 }
 const last=rows[rows.length-1]!.date;for(const g of goals){const s=state.get(g.id)!;if(s.atDeadlineMinor===null&&g.deadline>=start&&g.deadline<=last)s.atDeadlineMinor=s.projectedMinor;if(s.atDeadlineMinor!==null){const t=targets.get(g.id)!;s.shortfallAtDeadlineMinor=t>s.atDeadlineMinor?t-s.atDeadlineMinor:0n;}}
 const totalAllocated=[...state.values()].reduce((s,g)=>s+g.allocatedMinor,0n),totalUnallocated=rows.reduce((s,r)=>s+r.unallocatedMinor,0n);if(totalAllocated+totalUnallocated!==budget*BigInt(months))throw Error('Shared contribution pool mismatch');return{rows,goals:goals.map(g=>({...state.get(g.id)!,name:g.name,openingMinor:opening.get(g.id)!,targetMinor:targets.get(g.id)!,deadline:g.deadline})),totalAllocated,totalUnallocated,totalPool:budget*BigInt(months),actualFunding:false as const};
}
