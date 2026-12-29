import {describe,it,expect} from 'vitest';
import {writeFileSync} from 'node:fs';
import {buildSpendingBriefHtml} from '../services/spendingReportExport';
import type {ExpenseBudgetAnalysisModel} from '../services/expenseBudgetAnalysisModel';
import {nativeReportGroups,nativePeriodReportHtml, type NativePeriodReport} from '../services/recordedNativePeriodReport';
describe('report presentation stays source-safe',()=>{
 it('visual grouping preserves each native currency and card basis without added monetary totals',()=>{
 const make=(currency:'USD'|'SAR',basis:'cash_account'|'card_liability',category:string,credit:string)=>({currency,basis,category,credit,debit:'0.00',count:1,kind:'recorded_income' as const});
 const r={start:'2026-01-01',end:'2026-12-31',lines:[make('SAR','cash_account','Salary','100.01'),make('SAR','card_liability','<unsafe>','12.22'),make('USD','cash_account','Other','9.33')],held:2,excluded:1,exceptional:{lines:[],held:0}} as NativePeriodReport;
 const groups=nativeReportGroups(r);expect(groups).toHaveLength(3);expect(groups.map(g=>g.count)).toEqual([1,1,1]);
 const h=nativePeriodReportHtml(r);expect(h).toContain('Credit (USD)');expect(h).toContain('Credit (SAR)');expect(h).toContain('Card liability');expect(h).not.toContain('<unsafe>');expect(h).toContain('&lt;unsafe&gt;');expect(h).toContain('N/A');expect(h).not.toContain('121.56');expect(h).toContain('100.01');expect(h).toContain('12.22');expect(h).toContain('9.33');
 });
 it('spending print retains halalas, all categories and clear unbudgeted vs over-cap distinction',()=>{
 const m={scope:'personal',periodLabel:'Test <date>',summary:{expenseSar:123.45,budgetedSar:100.01,budgetVarianceSar:-23.44,savingsRatePct:null},categories:[{category:'<unsafe>',spentSar:123.45,limitSar:100.01,utilizationPct:123.4,status:'over'},{category:'No cap',spentSar:10.01,limitSar:0,utilizationPct:0,status:'no_budget'},...Array.from({length:21},(_,i)=>({category:'Category '+i,spentSar:1.23,limitSar:10.52,utilizationPct:11.7,status:'healthy'}))]} as ExpenseBudgetAnalysisModel;
 const h=buildSpendingBriefHtml(m);if(process.env.FINOVA_DESIGN_CAPTURE)writeFileSync(process.env.FINOVA_DESIGN_CAPTURE+'/spending.html',h);expect(h).toContain('123.45');expect(h).toContain('100.01');expect(h).toContain('123.4%');expect(h).toContain('style="width:100%"');expect(h).toContain('Category 20');expect(h).toContain('util unknown">N/A');expect(h).not.toContain('<unsafe>');expect(h).toContain('&lt;unsafe&gt;');expect(h).not.toContain('NaN');
 });
});
