import {describe,it,expect} from 'vitest';
import {projectSalaryBudgetPlan,distributeAnnualMinor,type SalaryBudgetPlan} from '../services/salaryBudgetPlanReview';
const item=(key:string,kind:SalaryBudgetPlan['items'][number]['kind'],major:number)=>({key,label:key,kind,minor:major*100});
const plan:SalaryBudgetPlan={year:2027,monthStartDay:28,salaryMinor:2106000,salaryProvisional:true,planningSarPerUsdHundredths:375,items:[
 ...[['Groceries',2500],['Utilities',1400],['Transportation',800],['Personal',1000],['Dining',800],['Kids Allowance',100],['Wife Allowance',500]].map(([k,v])=>item(String(k),'monthly_living',Number(v))),
 ...[['Shopping',4800],['Health',2400],['Home Maintenance',1000],['Annual Vacation',12000]].map(([k,v])=>item(String(k),'annual_envelope',Number(v))),
 {...item('Housing Rent','annual_envelope',18000),dues:[{date:'2027-01-01',minor:900000,basis:'planning_checkpoint',flexibilityNote:'Owner reports 1–2 months flexibility; contractual due day not verified.'},{date:'2027-07-01',minor:900000,basis:'planning_checkpoint',flexibilityNote:'Owner reports 1–2 months flexibility; contractual due day not verified.'}]},
 {...item('Dependent Fees','annual_envelope',19200),dues:[{date:'2027-06-01',minor:1920000,basis:'owner_readiness'}],provisional:true},
 {...item('Iqama Renewal','annual_envelope',500),dues:[{date:'2027-06-01',minor:50000,basis:'owner_readiness'}],provisional:true},
 item('House Savings','protected_savings',5500),item('Takaful','retirement',500),item('Emergency Fund','emergency_reserve',500)
],investments:[{key:'kid-a',label:'Child A',minorUsd:10000},{key:'kid-b',label:'Child B',minorUsd:10000},{key:'kid-c',label:'Child C',minorUsd:10000},{key:'self',label:'Personal',minorUsd:30000}]};
describe('Salary-cycle planning review with no cash availability assertion',()=>{
 it('preserves annual amounts exactly and allocates every halala once',()=>{
  for(const value of [100000,50000,0,1,12345]){
   const a=distributeAnnualMinor(value);expect(a).toHaveLength(12);expect(a.reduce((x,y)=>x+y,0)).toBe(value);expect(Math.max(...a)-Math.min(...a)).toBeLessThanOrEqual(1);
  }
  const p=projectSalaryBudgetPlan(plan);
  expect(p.annualLivingMinor).toBe(8520000);expect(p.annualEnvelopeMinor).toBe(5790000);
  expect(p.investUsdMinor).toBe(60000);expect(p.investSarMinor).toBe(225000);
  expect(p.annualTotalMinor).toBe(24810000);expect(p.annualConditionalRemainderMinor).toBe(462000);
  expect(p.months[0].start).toBe('2026-12-28');expect(p.months[11].end).toBe('2027-12-27');
  expect(p.actualFreeCashMinor).toBeNull();
 });
 it('does not assume January rent or June commitments are already funded; actual values are held',()=>{
  const p=projectSalaryBudgetPlan(plan);
  expect(p.commitments.find(c=>c.key==='Housing Rent:2027-01-01')).toMatchObject({requiredOpeningOrOtherFundingMinor:750000,actualAvailableMinor:null});
  expect(p.commitments.find(c=>c.key==='Housing Rent:2027-07-01')).toMatchObject({cumulativeDueMinor:1800000,requiredOpeningOrOtherFundingMinor:750000});
  expect(p.commitments.find(c=>c.key==='Dependent Fees:2027-06-01')).toMatchObject({requiredOpeningOrOtherFundingMinor:960000,actualAvailableMinor:null,provisional:true,flexibilityNote:null});
  expect(p.commitments.find(c=>c.key==='Iqama Renewal:2027-06-01')).toMatchObject({requiredOpeningOrOtherFundingMinor:24998,actualAvailableMinor:null,provisional:true});
 });
 it('uses owner-accepted recorded balance only as a provisional reference, and does not double count cumulative rent gaps',()=>{
  const p=projectSalaryBudgetPlan({...plan,referenceCash:{minor:3500000,asOf:'2026-12-22',basis:'owner_accepted_recorded_balance',unpostedMovements:true}});
  expect(p.referenceCash).toMatchObject({requiredOpeningOrOtherFundingMinor:1734998,conditionalReferenceAfterOpeningFundingMinor:1765002,actualAvailableMinor:null});expect(p.actualFreeCashMinor).toBeNull();
 });
 it('prevents duplicate allocations, noninteger money, invalid dates and negative targets',()=>{
  expect(()=>projectSalaryBudgetPlan({...plan,items:[...plan.items,plan.items[0]]})).toThrow();
  expect(()=>projectSalaryBudgetPlan({...plan,salaryMinor:1.01})).toThrow();
  expect(()=>projectSalaryBudgetPlan({...plan,items:[{...plan.items[0],minor:-1}]})).toThrow();
  expect(()=>projectSalaryBudgetPlan({...plan,items:[{...plan.items[11],dues:[{date:'2027-02-30',minor:1,basis:'confirmed_due'}]}]})).toThrow();
 });
});

import {buildSalaryBudgetPlanReport,salaryBudgetPlanReportHtml} from '../services/salaryBudgetPlanReport';
describe('Fiscal budget report export is explicit about policy vs actual evidence',()=>{
 it('includes the complete ending-year period exactly once without pretending available cash',()=>{
  const r=buildSalaryBudgetPlanReport(plan,0,'reviewed_not_applied',null,null);
  expect(r.yearStart).toBe('2026-12-28');expect(r.yearEnd).toBe('2027-12-27');expect(r.cycleStart).toBe('2026-12-28');expect(r.cycleEnd).toBe('2027-01-27');
  expect(r.annualPlannedSalaryMinor).toBe(25272000);expect(r.annualTotalMinor).toBe(24810000);expect(r.annualConditionalRemainderMinor).toBe(462000);expect(r.availableCashMinor).toBeNull();
  expect(r.items.every(i=>i.spentMinor===null&&i.remainingMinor===null)).toBe(true);expect(r.items.find(i=>i.category==='Housing Rent')?.annualTargetMinor).toBe(1800000);
  const html=salaryBudgetPlanReportHtml(r);expect(html).toContain('2026-12-28 — 2027-12-27');expect(html).toContain('Verified free cash: N/A');expect(html).toContain('248,100.00 SAR');expect(html).toContain('4,620.00 SAR');
 });
 it('accepts only exact compatible date/cap and spend evidence, excluding non-budget movements',()=>{
  const projection=projectSalaryBudgetPlan(plan),cycle=projection.months[0];
  const rows=projection.allocations.filter(a=>a.kind==='monthly_living'||a.kind==='annual_envelope').map(a=>({category:a.label,period:a.kind==='annual_envelope'?'yearly':'monthly',limit_minor:String(a.minor),spent_minor:'100',remaining_minor:String(a.minor-100),period_start:a.kind==='annual_envelope'?projection.start:cycle.start,period_end:a.kind==='annual_envelope'?projection.end:cycle.end}));
  const scope={status:'verified' as const,source_asof:'2027-01-10',year_start:projection.start,year_end:projection.end,rows,education_gross_year_minor:'1234',education_gross_month_minor:'1234'};
  const exact=buildSalaryBudgetPlanReport(plan,0,'active_policy',scope,'2027-01-10');expect(exact.actualState).toBe('verified');expect(exact.educationGrossYearMinor).toBe('1234');expect(exact.items.find(i=>i.category==='Utilities')?.spentMinor).toBe('100');expect(exact.items.find(i=>i.category==='House Savings')?.spentMinor).toBeNull();
  const stale=buildSalaryBudgetPlanReport(plan,0,'active_policy',scope,'2027-01-11');expect(stale.actualAsOf).toBeNull();expect(stale.items.every(i=>i.spentMinor===null)).toBe(true);
  const wrong=buildSalaryBudgetPlanReport(plan,0,'active_policy',{...scope,rows:[...rows.slice(1),{...rows[0],remaining_minor:'999'}]},'2027-01-10');expect(wrong.actualAsOf).toBeNull();expect(wrong.items.every(i=>i.spentMinor===null)).toBe(true);
 });
 it('reports reviewed advance school service attribution in next fiscal year without duplicating actual cash amounts',()=>{
  const invoices=[{id:'early',sourceId:'paid-source',postedOn:'2026-12-26',paidMinor:80000,eligibleMinor:80000,servicePeriodStart:'2026-12-28',servicePeriodEnd:'2027-01-27',servicePeriodProofId:'confirmed-service'}];
  const r=buildSalaryBudgetPlanReport(plan,0,'reviewed_not_applied',null,null,invoices);expect(r.educationServicePeriod?.cycle.allocatedServiceMinor).toBe(80000);expect(r.educationServicePeriod?.year.allocatedServiceMinor).toBe(80000);expect(r.educationGrossYearMinor).toBeNull();expect(r.annualTotalMinor).toBe(24810000);expect(salaryBudgetPlanReportHtml(r)).toContain('selected cycle 800.00 SAR');
 });

});
