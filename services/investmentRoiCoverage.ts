import type { PlatformCardMetrics } from './investmentPlatformCardMetrics';

export type RoiCoverageRow = { name: string; statementVerified?:boolean; statementAsOf?:string; evidenceRef?:string; metrics: Pick<PlatformCardMetrics,'roiQuality'|'netCapitalSAR'|'totalGainLossSAR'|'roiPct'> };
export function buildInvestmentRoiCoverage(rows: readonly RoiCoverageRow[]) {
  const validCutoff=(v?:string)=>typeof v==='string'&&/^\d{4}-\d{2}-\d{2}T/.test(v)&&Number.isFinite(Date.parse(v))&&/(?:Z|[+-]\d{2}:\d{2})$/.test(v);
  const exactMinor=(v:number)=>Number.isFinite(v)&&Number.isSafeInteger(Math.round(v*100))&&Math.abs(v*100-Math.round(v*100))<1e-7;
  const included = rows.filter(({metrics:m,statementVerified,statementAsOf,evidenceRef}) => m.roiQuality === 'recorded' && statementVerified===true &&
    validCutoff(statementAsOf) && !!evidenceRef?.trim() && exactMinor(m.netCapitalSAR) && m.netCapitalSAR > 0 && exactMinor(m.totalGainLossSAR) && m.roiPct !== null);
  const cutoffs=[...new Set(included.map(r=>r.statementAsOf!))];
  const groups = cutoffs.flatMap(asOf => {
    const subset=included.filter(r=>r.statementAsOf===asOf);
    const unique=new Set(subset.map(r=>r.evidenceRef));
    if(!subset.length||unique.size!==subset.length)return [];
    const capitalMinor=subset.reduce((s,r)=>s+BigInt(Math.round(r.metrics.netCapitalSAR*100)),0n);
    const growthMinor=subset.reduce((s,r)=>s+BigInt(Math.round(r.metrics.totalGainLossSAR*100)),0n);
    if(capitalMinor<=0n||!Number.isSafeInteger(Number(capitalMinor))||!Number.isSafeInteger(Number(growthMinor)))return [];
    return [{quality:'recorded' as const,asOf,names:subset.map(r=>r.name),capitalSar:Number(capitalMinor)/100,growthSar:Number(growthMinor)/100,roiPct:100*Number(growthMinor)/Number(capitalMinor)}];
  });
  const includedKeys=new Set(groups.flatMap(g=>included.filter(r=>r.statementAsOf===g.asOf)));
  return {total:rows.length,covered:groups.reduce((s,g)=>s+g.names.length,0),groups,
    missing:rows.filter(r=>!includedKeys.has(r)).map(r=>r.name)};
}
