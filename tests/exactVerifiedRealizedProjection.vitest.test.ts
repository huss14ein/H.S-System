import {describe,it,expect} from 'vitest';
import {buildExactVerifiedRealizedProjection,decimalRational,renderDisplay,type ExactAuditedScope,type ExactAuditedExecution} from '../services/exactVerifiedRealizedProjection';
const buy:ExactAuditedExecution={id:'buy',sourceHash:'a'.repeat(64),date:'2025-03-10',time:'09:10:00',rank:0,type:'buy',quantity:'2',displayedPriceUsd:'51.235',sourceReportedCashSar:'384.2625'};
const sell:ExactAuditedExecution={id:'sell',sourceHash:'b'.repeat(64),date:'2025-03-10',time:'10:10:00',rank:1,type:'sell',quantity:'1',displayedPriceUsd:'40',sourceReportedCashSar:'150.000001'};
const scope:ExactAuditedScope={portfolioId:'fixture',referenceFxSarPerUsd:'3.75',referenceFxKind:'finova_reference_not_execution_fx',symbols:[{symbol:'FIXTURE',state:'verified_gross_basis',auditId:'audit',fifoRealizedExactUsd:'-11.235',finalQuantity:'1',executionRows:[buy,sell]}]};
describe('exact audited source-price FIFO, not net ROI',()=>{
 it('preserves exact source decimal amounts and rounds display only',()=>{
  const r=buildExactVerifiedRealizedProjection(scope);
  expect(r.verifiedGrossSubtotalUsd).toEqual({numerator:'-2247',denominator:'200'});
  expect(r.verifiedGrossSubtotalDisplayUsd).toBe('-11.24');
  expect(r.verifiedUnclassifiedDifferenceSar).toEqual({numerator:'1',denominator:'1000000'});
  expect(r.netRealized).toBe('unavailable');expect(r.notPortfolioRoi).toBe(true);
  expect(renderDisplay(decimalRational('-0.005'))).toBe('-0.01');
 });
 it('does not silently use rounded or duplicated proof',()=>{
  expect(buildExactVerifiedRealizedProjection({...scope,symbols:[{...scope.symbols[0],fifoRealizedExactUsd:'-11.24'}]}).verifiedCount).toBe(0);
  expect(buildExactVerifiedRealizedProjection({...scope,symbols:[...scope.symbols,{...scope.symbols[0],symbol:'OTHER',auditId:'other'}]}).verifiedCount).toBe(0);
  const partial=buildExactVerifiedRealizedProjection({...scope,symbols:[...scope.symbols,{symbol:'UNKNOWN',state:'incomplete'}]});
  expect(partial.completeGrossScope).toBe(false);expect(partial.verifiedCount).toBe(1);
 });
});
