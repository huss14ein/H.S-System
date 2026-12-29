export type DatedMetric = {period:string; value:number};
export type AnnualResearchMetric = {key:string; rows:DatedMetric[]; gaps:number;};
const record=(x:unknown):x is Record<string,unknown>=>!!x&&typeof x==='object'&&!Array.isArray(x);
const validDay=(v:unknown,today:string):v is string=>typeof v==='string'&&/^\d{4}-\d{2}-\d{2}$/.test(v)&&v<=today&&Number.isFinite(Date.parse(v))&&new Date(v).toISOString().slice(0,10)===v;
export function normalizeAnnualResearchMetrics(raw:unknown,expectedSymbol:string,today:string):AnnualResearchMetric[]{
 if(!record(raw)||typeof raw.symbol!=='string'||raw.symbol.toUpperCase()!==expectedSymbol.toUpperCase()||!record(raw.series))return [];
 // Annual and quarterly values must never be mixed. No inference from flat undated series.
 if(!record(raw.series.annual))return [];
 const results:AnnualResearchMetric[]=[];
 for(const [key,values] of Object.entries(raw.series.annual)){
  if(!/^[A-Za-z0-9 _./%-]{1,100}$/.test(key)||!Array.isArray(values))continue;
  const entries=new Map<string,number>(),invalid=new Set<string>();
  for(const row of values){
   if(!record(row)||!validDay(row.period,today)||typeof row.v!=='number'||!Number.isFinite(row.v))continue;
   if(entries.has(row.period)&&entries.get(row.period)!==row.v){invalid.add(row.period);continue;}
   entries.set(row.period,row.v);
  }
  const dates=[...entries.entries()].filter(([d])=>!invalid.has(d)).sort(([a],[b])=>b.localeCompare(a));
  // At most one period per calendar year; ambiguity is held, not resolved by selecting a date.
  const rows=dates.filter(([d])=>dates.filter(([other])=>other.slice(0,4)===d.slice(0,4)).length===1).slice(0,10).map(([period,value])=>({period,value}));
  if(rows.length){const years=Number(rows[0].period.slice(0,4))-Number(rows[rows.length-1].period.slice(0,4))+1;results.push({key,rows,gaps:Math.max(0,years-rows.length)});}
 }
 return results.sort((a,b)=>a.key.localeCompare(b.key));
}
