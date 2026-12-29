import type {AnnualResearchMetric} from './researchProviderMetrics';
export type ResearchScreenCandidate={symbol:string;annual:AnnualResearchMetric[];sharia?:{status:'pass'|'fail'|'unknown';asOf:string;validUntil:string;source:string}};
export type ResearchScreenRule={key:string;operator:'min'|'max';threshold:string;period:string};
export type ScreenResult={symbol:string;status:'match'|'non-match'|'unassessed';details:string[];values:Record<string,number>};
const validDate=(s:string,today:string)=>/^\d{4}-\d{2}-\d{2}$/.test(s)&&s<=today&&Number.isFinite(Date.parse(s))&&new Date(s).toISOString().slice(0,10)===s;
export function evaluateResearchScreener(candidates:ResearchScreenCandidate[],rules:ResearchScreenRule[],shariaOnly:boolean,today:string):ScreenResult[]{
 const valid=rules.length>=1&&rules.length<=5&&rules.every(r=>r.key.trim()&&['min','max'].includes(r.operator)&&/^[-]?\d{1,12}(?:\.\d{1,8})?$/.test(r.threshold)&&validDate(r.period,today));
 return candidates.map(c=>{
  const values:Record<string,number>={},details:string[]=[];let unknown=!valid,failed=false;
  if(!valid)details.push('Provide 1–5 valid dated comparable metric rules.');
  if(valid)for(const r of rules){const metric=c.annual.find(m=>m.key===r.key),row=metric?.rows.find(m=>m.period===r.period);if(!row){unknown=true;details.push(r.key+' unavailable for '+r.period);continue;}values[r.key+' · '+r.period]=row.value;const match=r.operator==='min'?row.value>=Number(r.threshold):row.value<=Number(r.threshold);if(!match)failed=true;details.push(r.key+' '+(match?'meets':'does not meet')+' entered rule');}
  if(shariaOnly){
   const s=c.sharia;
   if(!s||s.status==='unknown'||!s.source.trim()||/^\s*(javascript|data):/i.test(s.source)||!validDate(s.asOf,today)||!validDate(s.validUntil,'9999-12-31')||s.validUntil<today||s.validUntil<s.asOf){unknown=true;details.push('Current source-dated Sharia screening evidence required.');}
   else if(s.status==='fail'){failed=true;details.push('Source screening status: fail.');}else details.push('User-entered source screening status: pass; not independently certified.');
  }
  return{symbol:c.symbol,status:failed?'non-match':unknown?'unassessed':'match',details,values};
 });
}
export function parseResearchTickerList(text:string):string[]|null{
 const rows=text.trim().toUpperCase().split(/[\s,;]+/).filter(Boolean);
 if(!rows.length||rows.length>10||rows.some(x=>!/^[A-Z0-9]{1,12}(?:[.\-][A-Z0-9]{1,6})?$/.test(x)))return null;
 return [...new Set(rows)];
}
export function sortResearchScreen(rows:readonly ScreenResult[],key:string,direction:'asc'|'desc'):ScreenResult[]{
 const order={'match':0,'unassessed':1,'non-match':2};
 return [...rows].sort((a,b)=>{
  const status=order[a.status]-order[b.status];if(status)return status;
  if(key){const av=a.values[key],bv=b.values[key],hasA=typeof av==='number',hasB=typeof bv==='number';if(hasA!==hasB)return hasA?-1:1;if(hasA&&hasB&&av!==bv)return direction==='asc'?av-bv:bv-av;}
  return a.symbol.localeCompare(b.symbol);
 });
}
