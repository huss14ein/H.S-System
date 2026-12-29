import {describe,expect,it} from 'vitest';
import {readFileSync} from 'node:fs';
import {countsAsExpenseForCashflowKpi,countsAsIncomeForCashflowKpi,isRetirementProviderNeutral,isExcludedFromCashflowKpis} from '../services/transactionFilters';
describe('retirement provider contribution classification',()=>{
 it('existing independently recognized principal/refund/payout is not daily expense or earned income; ordinary fee and charge still count',()=>{
 for(const category of ['Verified retirement contribution','Verified retirement principal refund','Verified retirement withdrawal']){
 const e={category,type:'expense'},i={category,type:'income'};expect(isRetirementProviderNeutral(e)).toBe(true);expect(countsAsExpenseForCashflowKpi(e)).toBe(false);expect(countsAsIncomeForCashflowKpi(i)).toBe(false);expect(isExcludedFromCashflowKpis(e)).toBe(true);}
 expect(countsAsExpenseForCashflowKpi({category:'Bank fee',type:'expense'})).toBe(true);expect(countsAsExpenseForCashflowKpi({category:'Ordinary purchase',type:'expense'})).toBe(true);expect(countsAsIncomeForCashflowKpi({category:'Salary',type:'income'})).toBe(true);
 });
 it('keeps unaggregated retirement provider scope source-only in investment, snapshot, Zakat and global AI consumers',()=>{
 for(const f of ['components/SourceInvestmentAuthorityPanel.tsx','services/netWorthSnapshotCapture.ts','pages/Zakat.tsx','services/aiPersonalWealthGrounding.ts'])expect(readFileSync(f,'utf8')).toContain('retirementProviderScopeHeld');
 expect(readFileSync('pages/Investments.tsx','utf8')).toContain('<RetirementProviderPanel/>');
 });
});
