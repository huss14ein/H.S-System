import {describe,expect,it} from 'vitest';
import {readFileSync} from 'node:fs';
import {hasUnverifiedInvestmentScope} from '../components/SourceInvestmentAuthorityPanel';
import type {FinancialData} from '../types';
const scope=(v:Partial<FinancialData>={})=>v as FinancialData;
describe('consolidated investment source guard',()=>{
 it('does not treat missing or empty review as proof of investment completeness',()=>{
  expect(hasUnverifiedInvestmentScope(undefined)).toBe(true);
  expect(hasUnverifiedInvestmentScope(scope())).toBe(false);
  for(const key of ['investments','investmentTransactions','sukukPositions','pensionAccounts','commodityHoldings'] as const)expect(hasUnverifiedInvestmentScope(scope({[key]:[{}]}))).toBe(true);
  expect(hasUnverifiedInvestmentScope(scope({accounts:[{type:'Investment'} as FinancialData['accounts'][number]]}))).toBe(true);
  expect(hasUnverifiedInvestmentScope(scope({assets:[{type:'Islamic finance instruments'} as FinancialData['assets'][number]]}))).toBe(true);
 });
 it('gates report and wealth route legacy computation before rendering',()=>{
  const shell=readFileSync('components/AuthenticatedAppShell.tsx','utf8');
  for(const name of ['Summary','Wealth Analytics','Analysis','Wealth Ultra'])expect(shell).toContain("case '"+name+"':\n        return <SourceHeldWealthContent");
  const report=readFileSync('components/reports/PeriodFinancialReportModal.tsx','utf8');
  expect(report).toContain('if(held||nativeCurrencyHeld||activeSalaryPolicy)return <Modal');
  expect(report).toContain('if(maskSensitive)return <Modal');
  expect(report).toContain('if(!auth?.isAdmin)return <Modal');
  expect(report).toContain('<RecordedNativePeriodReport/>');
  expect(report).toContain('return <LegacyPeriodFinancialReportModal');
 });
});
