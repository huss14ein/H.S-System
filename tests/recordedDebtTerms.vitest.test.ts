import {describe,it,expect} from 'vitest';
import {recordedDebtTerms} from '../services/recordedDebtTerms';
import type {Liability} from '../types';
const row=(id:string,apr?:number,minPayment?:number):Liability=>({id,name:id,type:'Loan',status:'Active',amount:-519,apr,minPayment});
describe('recorded debt terms, never guessed',()=>{
 it('requires actual recorded APR/minimum and excludes receivables and paid debt',()=>{const r=recordedDebtTerms([row('a',0,15.02),row('b',4.8,20.11),{...row('paid'),status:'Paid'},{...row('receivable'),type:'Receivable',amount:100}]);expect(r.complete).toBe(true);expect(r.payoffOrder.map(x=>x.id)).toEqual(['b','a']);expect(r.monthlyPayments).toBeCloseTo(35.13);});
 it('does not guess payment or rate, or imply a complete payoff order',()=>{const r=recordedDebtTerms([row('a',undefined,10),row('b',2,20)]);expect(r.complete).toBe(false);expect(r.monthlyPayments).toBeNull();expect(r.payoffOrder).toEqual([]);expect(r.unknown.map(x=>x.id)).toEqual(['a']);});
});
