import {describe,it,expect} from 'vitest';
import {buildInvestmentRoiCoverage} from '../services/investmentRoiCoverage';
describe('incomplete full investment ROI coverage display',()=>{
 it('only independently verified recorded subsets, weighted by net capital',()=>{
  const result=buildInvestmentRoiCoverage([
    {name:'Test A',metrics:{roiQuality:'estimated',netCapitalSAR:1000,totalGainLossSAR:100,roiPct:10}},
    {name:'Test B',metrics:{roiQuality:'estimated',netCapitalSAR:2000,totalGainLossSAR:-300,roiPct:-15}},
    {name:'Test C',statementVerified:true,statementAsOf:'2026-01-01T09:00:00+03:00',evidenceRef:'fixture-proof',metrics:{roiQuality:'recorded',netCapitalSAR:500,totalGainLossSAR:50,roiPct:10}},
    {name:'Incomplete',metrics:{roiQuality:'incomplete',netCapitalSAR:1000,totalGainLossSAR:999,roiPct:null}},
    {name:'Recovered',metrics:{roiQuality:'estimated',netCapitalSAR:0,totalGainLossSAR:1,roiPct:null}},
  ]);
  expect(result.total).toBe(5);expect(result.covered).toBe(1);expect(result.missing).toEqual(['Test A','Test B','Incomplete','Recovered']);
  expect(result.groups[0]).toMatchObject({quality:'recorded',capitalSar:500,growthSar:50,roiPct:10});
  expect(result.groups).toHaveLength(1);
 });
 it('keeps verified marks at distinct cutoffs separate and requires exact minor-unit evidence',()=>{
  const row={name:'Verified A',statementVerified:true,statementAsOf:'2026-01-01T09:00:00+03:00',evidenceRef:'fixture-a',metrics:{roiQuality:'recorded' as const,netCapitalSAR:100.01,totalGainLossSAR:1.02,roiPct:1.0199}};
  const second={...row,name:'Verified B',evidenceRef:'fixture-b',metrics:{...row.metrics,netCapitalSAR:200.02,totalGainLossSAR:2.03}};
  const later={...row,name:'Later',statementAsOf:'2026-01-02T09:00:00+03:00',evidenceRef:'fixture-c'};
  const offCent={...row,name:'Invalid precision',evidenceRef:'fixture-d',metrics:{...row.metrics,totalGainLossSAR:0.001}};
  const missingDate={...row,name:'Missing date',statementAsOf:undefined,evidenceRef:'fixture-e'};
  const result=buildInvestmentRoiCoverage([row,second,later,offCent,missingDate]);
  expect(result.covered).toBe(3); expect(result.groups).toHaveLength(2);
  expect(result.groups[0]).toMatchObject({capitalSar:300.03,growthSar:3.05});
  expect(result.missing).toEqual(['Invalid precision','Missing date']);
  expect(buildInvestmentRoiCoverage([row,{...row,name:'Duplicate'}]).covered).toBe(0);
 });
 it('does not present unavailable or undefined quality as precise return',()=>{
  expect(buildInvestmentRoiCoverage([{name:'Unknown',metrics:{netCapitalSAR:1000,totalGainLossSAR:1,roiPct:1}}]).groups).toEqual([]);
 });
});
