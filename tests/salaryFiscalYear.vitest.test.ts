import { describe,expect,it } from 'vitest';
import { salaryFiscalYearKeys,salaryFiscalYearOfDate,salaryFiscalYearRange,salaryFiscalYearToDate } from '../services/salaryFiscalYear';
import { financialMonthRangeFromKey } from '../utils/financialMonth';
import { resolvePeriodReportWindow } from '../services/periodReportWindow';
const date=(d:Date)=>[d.getFullYear(),String(d.getMonth()+1).padStart(2,'0'),String(d.getDate()).padStart(2,'0')].join('-');
describe('Salary fiscal year (ending-year display without key migration)',()=>{
 it('FY2027 contains all twelve cycles including December 28 2026 and excludes December 28 2027',()=>{
  const r=salaryFiscalYearRange(2027,28);
  expect(date(r.start)).toBe('2026-12-28');expect(date(r.end)).toBe('2027-12-27');
  expect(r.keys[0]).toEqual({year:2026,month:12});expect(r.keys[11]).toEqual({year:2027,month:11});
  expect(salaryFiscalYearOfDate('2026-12-27',28)).toBe(2026);
  expect(salaryFiscalYearOfDate('2026-12-28',28)).toBe(2027);
  expect(salaryFiscalYearOfDate('2027-01-01',28)).toBe(2027);
  expect(salaryFiscalYearOfDate('2027-12-27',28)).toBe(2027);
  expect(salaryFiscalYearOfDate('2027-12-28',28)).toBe(2028);
 });
 it('cycles and years are adjacent and disjoint (every local date exactly once)',()=>{
  for(const year of [2026,2027,2028]) {
   const r=salaryFiscalYearRange(year,28), periods=r.keys.map(k=>financialMonthRangeFromKey(k,28));
   for(let i=1;i<12;i++)expect(periods[i].start.getTime()).toBe(periods[i-1].end.getTime()+1);
   expect(salaryFiscalYearRange(year+1,28).start.getTime()).toBe(r.end.getTime()+1);
   const seen=new Set<string>();
   for(let d=new Date(r.start);d<=r.end;d.setDate(d.getDate()+1)) {
    expect(periods.filter(p=>d>=p.start&&d<=p.end)).toHaveLength(1);
    expect(salaryFiscalYearOfDate(d,28)).toBe(year);seen.add(date(d));
   }
   expect(seen.size).toBe(year===2028?366:365);
  }
 });
 it('calendar-start accounts remain calendar years and as-of date never overstates period',()=>{
  expect(salaryFiscalYearKeys(2027,1)[0]).toEqual({year:2027,month:1});
  const r=salaryFiscalYearToDate(new Date(2026,11,30,9),28);
  expect(r.year).toBe(2027);expect(r.keys).toHaveLength(1);expect(date(r.end)).toBe('2026-12-30');
 });
 it('FY and YTD report start in December while CY remains calendar and each shows dates',()=>{
  const now=new Date(2027,0,15,13);
  for(const preset of ['FY','YTD'] as const){
   const r=resolvePeriodReportWindow({preset,monthStartDay:28,now});
   expect(r.startIso).toBe('2026-12-28');expect(r.endIso).toBe('2027-01-15');
   expect(r.finKeys).toEqual([{year:2026,month:12}]);
  }
  const cy=resolvePeriodReportWindow({preset:'CY',monthStartDay:28,now});
  expect(cy.startIso).toBe('2027-01-01');expect(cy.endIso).toBe('2027-01-15');
 });
});
