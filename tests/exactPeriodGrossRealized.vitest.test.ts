import {expect,it} from 'vitest';
import {exactPeriodGrossRealized} from '../services/exactPeriodGrossRealized';
import type {ExactAuditedScope,ExactAuditedExecution,ExactAuditedSymbol} from '../services/exactVerifiedRealizedProjection';
const e=(id:string,type:'buy'|'sell',quantity:string,price:string,date:string):ExactAuditedExecution=>({id,sourceHash:id.padStart(64,'0'),type,quantity,displayedPriceUsd:price,sourceReportedCashSar:'1',date,time:'10:00:00',rank:0});
const a:ExactAuditedSymbol={symbol:'FIXA',state:'verified_gross_basis',auditId:'audit-a',fifoRealizedExactUsd:'-11.235',finalQuantity:'1',executionRows:[e('1','buy','2','51.235','2023-01-01'),e('2','sell','1','40','2023-02-01')]};
const b:ExactAuditedSymbol={symbol:'FIXB',state:'verified_gross_basis',auditId:'audit-b',fifoRealizedExactUsd:'0.005',finalQuantity:'0',executionRows:[e('3','buy','1','10.004','2023-01-01'),e('4','sell','1','10.009','2023-02-01')]};
const scope=(symbols:ExactAuditedSymbol[]):ExactAuditedScope=>({portfolioId:'synthetic',referenceFxSarPerUsd:'3.75',referenceFxKind:'finova_reference_not_execution_fx',symbols});
it('replays opening lots and accumulates fractional sales before display rounding',()=>{
 const p=exactPeriodGrossRealized(scope([a,b]),'2023-02-01','2023-02-28');
 expect(p.grossVerifiedSubtotalUsd).toEqual({numerator:'-1123',denominator:'100'});expect(p.grossVerifiedSubtotalDisplayUsd).toBe('-11.23');
 expect(p.saleCount).toBe(2);expect(p.netRealized).toBe('unavailable');expect(p.portfolioRoi).toBe('not_derived');
});
it('partial or no sales never implies complete interval or numeric zero',()=>{
 const p=exactPeriodGrossRealized(scope([a,{symbol:'UNKNOWN',state:'incomplete'}]),'2023-02-01','2023-02-28');expect(p.coverage).toBe('partial');expect(p.grossVerifiedSubtotalDisplayUsd).toBe('-11.24');
 const q=exactPeriodGrossRealized(scope([a]),'2023-02-02','2023-02-28');expect(q.saleCount).toBe(0);expect(q.grossVerifiedSubtotalUsd).toBeNull();
 expect(exactPeriodGrossRealized(scope([{...a,fifoRealizedExactUsd:'-11.24'}]),'2023-02-01','2023-02-28').coverage).toBe('unavailable');
 expect(()=>exactPeriodGrossRealized(scope([a]),'2023-02-30','2023-03-01')).toThrow();
});
