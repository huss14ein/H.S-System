import {describe,it,expect} from 'vitest';
import {countsAsExpenseForCashflowKpi,countsAsIncomeForCashflowKpi,isExcludedFromCashflowKpis,EXCEPTIONAL_PRINCIPAL,EXCEPTIONAL_CANCELLED_PAYMENT} from '../services/transactionFilters';
import {exceptionEconomicStatusHeld} from '../hooks/useExceptionEconomicHold';
describe('verified exceptional classifications',()=>{
 it('keeps independently recognized principal and fully cancelled movements neutral without changing ordinary expense or income semantics',()=>{
 for(const category of [EXCEPTIONAL_PRINCIPAL,EXCEPTIONAL_CANCELLED_PAYMENT]) for(const type of ['expense','income']){
 const row={category,type};
 expect(countsAsIncomeForCashflowKpi(row)).toBe(false);
 expect(countsAsExpenseForCashflowKpi(row)).toBe(false);
 expect(isExcludedFromCashflowKpis(row)).toBe(true);
 }
 expect(countsAsExpenseForCashflowKpi({category:'Ordinary',type:'expense'})).toBe(true);
 expect(countsAsIncomeForCashflowKpi({category:'Ordinary',type:'income'})).toBe(true);
 });
 it('fails closed when recognized principal valuation or additional review is unsupported or response malformed',()=>{
 const valid={status:'applied',unvalued_principal_held:false,unresolved_recognition_held:false};
 expect(exceptionEconomicStatusHeld([valid])).toBe(false);
 expect(exceptionEconomicStatusHeld([{...valid,unvalued_principal_held:true}])).toBe(true);
 expect(exceptionEconomicStatusHeld([{...valid,unresolved_recognition_held:true}])).toBe(true);
 expect(exceptionEconomicStatusHeld([{...valid,status:'stale'}])).toBe(true);
 expect(exceptionEconomicStatusHeld([{}])).toBe(true);
 expect(exceptionEconomicStatusHeld(null)).toBe(true);
 });
});
