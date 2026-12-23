import assert from 'node:assert/strict';
import {decimalRational,rational,renderDisplay,addR,divR,buildExactVerifiedRealizedProjection} from '../services/exactVerifiedRealizedProjection.ts';
const event=(id,type,quantity,price,cash,rank=0)=>({id,sourceHash:id.repeat(64).slice(0,64),date:'2025-03-10',time:'09:00:0'+rank,rank,type,quantity,displayedPriceUsd:price,sourceReportedCashSar:cash});
const a=event('a','buy','2','51.235','384.2625'),b=event('b','sell','1','40','150',1);
const symbol=(symbol,events,realized,qty,auditId=symbol)=>({symbol,state:'verified_gross_basis',auditId,fifoRealizedExactUsd:realized,finalQuantity:qty,executionRows:events});
const scope={portfolioId:'fixture',referenceFxSarPerUsd:'3.75',referenceFxKind:'finova_reference_not_execution_fx',symbols:[symbol('A',[a,b],'-11.235','1')]};
const r=buildExactVerifiedRealizedProjection(scope);
assert.deepEqual(r.verifiedGrossSubtotalUsd,{numerator:'-2247',denominator:'200'});
assert.equal(r.verifiedGrossSubtotalDisplayUsd,'-11.24');assert.equal(r.completeGrossScope,true);assert.equal(r.netRealized,'unavailable');assert.equal(r.notPortfolioRoi,true);
assert.deepEqual(r.rows[0].openWacAverageUsd,{numerator:'10247',denominator:'200'});
assert.equal(r.rows[0].sourceDifferences.length,0);
// Source price and source SAR cash are independent facts, even when they differ.
const mismatch=buildExactVerifiedRealizedProjection({...scope,symbols:[symbol('A',[a,{...b,sourceReportedCashSar:'150.000001'}],'-11.235','1')]});
assert.deepEqual(mismatch.rows[0].unclassifiedDifferenceSar,{numerator:'1',denominator:'1000000'});
assert.deepEqual(mismatch.rows[0].sourceDifferences[0].sourceSar,{numerator:'150000001',denominator:'1000000'});
assert.equal(mismatch.rows[0].netRealized,'unavailable');
// WAC (1+2) / 3 example more obviously repeating: 1 unit at 1 + 2 units at 2 -> 5/3, sell 1.
const c=event('c','buy','1','1','3.75'),d=event('d','buy','2','2','15',1),e=event('e','sell','1','3','11.25',2);
const repeating=buildExactVerifiedRealizedProjection({...scope,symbols:[symbol('B',[c,d,e],'2','2')]});
assert.deepEqual(repeating.rows[0].openWacAverageUsd,{numerator:'5',denominator:'3'});
assert.deepEqual(repeating.rows[0].openWacBasisUsd,{numerator:'10',denominator:'3'});
assert.deepEqual(repeating.rows[0].openFifoLots[0].costBasisUsd,{numerator:'4',denominator:'1'});
const partial=buildExactVerifiedRealizedProjection({...scope,symbols:[...scope.symbols,{symbol:'UNKNOWN',state:'incomplete',reason:'Missing statement.'}]});
assert.equal(partial.completeGrossScope,false);assert.equal(partial.verifiedCount,1);assert.equal(partial.totalSymbols,2);assert.deepEqual(partial.verifiedGrossSubtotalUsd,r.verifiedGrossSubtotalUsd);
const duplicate=buildExactVerifiedRealizedProjection({...scope,symbols:[...scope.symbols,symbol('OTHER',[a,b],'-11.235','1')]});
assert.equal(duplicate.verifiedCount,0);assert.equal(duplicate.verifiedGrossSubtotalUsd,null);
for(const bad of [symbol('A',[a,b],'-11.24','1'),symbol('A',[a,b],'-11.235','2'),symbol('A',[b,a],'-11.235','1'),symbol('A',[a,{...b,quantity:'3'}],'-11.235','1'),symbol('A',[a,{...b,displayedPriceUsd:40}],'-11.235','1')]) assert.equal(buildExactVerifiedRealizedProjection({...scope,symbols:[bad]}).verifiedCount,0);
assert.equal(renderDisplay(divR(rational(2n),rational(3n))),'0.67');assert.equal(renderDisplay(decimalRational('-0.005')),'-0.01');assert.throws(()=>decimalRational(11.235));assert.deepEqual(addR(rational(1n,3n),rational(2n,3n)),rational(1n));
console.log('PASS exact rational projection: decimals without JS Number, no intermediate rounding, exact FIFO & rational WAC, source cash difference segregated, no ROI/capital/cash mutation, stale/duplicate/incomplete fail closed');
