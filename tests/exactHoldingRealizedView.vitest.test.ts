import { describe, expect, it } from 'vitest';
import {selectExactHoldingRealizedView} from '../services/exactHoldingRealizedView';
import type {ExactAuditedScope} from '../services/exactVerifiedRealizedProjection';

const e=(id:string,side:'buy'|'sell',price:string,cash:string,rank:number)=>({id,sourceHash:(rank+1).toString(16).repeat(64),date:'2023-01-01',time:'12:00:0'+rank,rank,type:side,quantity:'1',displayedPriceUsd:price,sourceReportedCashSar:cash});
const scope:ExactAuditedScope={portfolioId:'fixture',referenceFxSarPerUsd:'3.75',referenceFxKind:'finova_reference_not_execution_fx',symbols:[
 {symbol:'FIXA',state:'verified_gross_basis',auditId:'a1',fifoRealizedExactUsd:'-17.235',finalQuantity:'0',executionRows:[e('b','buy','32.345','121.29375',0),e('s','sell','15.110','56.6625',1)]},
 {symbol:'FIXB',state:'incomplete',reason:'Subsequent trade requires new evidence.'},
]};
describe('ordinary holding exact annotation uses shared rational replay without legacy fallback',()=>{
 it('preserves fraction and rounds only display; no brokerage net or ROI assertion',()=>{
  const [r]=selectExactHoldingRealizedView(scope,'fixture',['FIXA']);
  expect(r).toMatchObject({symbol:'FIXA',status:'verified_gross_basis',exactGrossUsd:{numerator:'-3447',denominator:'200'},displayGrossUsd:'-17.24',netRealized:'unavailable'});
 });
 it('fails closed for missing/invalid/incomplete rows, not rounded values',()=>{
  const r=selectExactHoldingRealizedView(scope,'fixture',['FIXB','UNKNOWN']);
  expect(r).toEqual([{symbol:'FIXB',status:'unavailable'},{symbol:'UNKNOWN',status:'unavailable'}]);
  expect(()=>selectExactHoldingRealizedView(scope,'other',['FIXA'])).toThrow('identity mismatch');
  const invalid={...scope,symbols:[{...scope.symbols[0],fifoRealizedExactUsd:'-17.24'}]};
  expect(selectExactHoldingRealizedView(invalid,'fixture',['FIXA'])).toEqual([{symbol:'FIXA',status:'unavailable'}]);
 });
 it('rejects duplicate scope symbols and cannot count one source twice',()=>{
  const dup={...scope,symbols:[scope.symbols[0],scope.symbols[0]]};
  expect(selectExactHoldingRealizedView(dup,'fixture',['FIXA','FIXA'])).toEqual([{symbol:'FIXA',status:'unavailable'}]);
 });
});
