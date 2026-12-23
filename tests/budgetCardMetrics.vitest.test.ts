import { describe, expect, it } from 'vitest';
import { dedupeBudgetRowsForFinancialView } from '../utils/financialMonth';
import { annualEnvelopeForBudgetRow, buildBudgetCardVisualMetrics, yearlyBudgetDisplayEvidence } from '../services/budgetCardMetrics';
import type { Budget } from '../types';

describe('buildBudgetCardVisualMetrics', () => {
    it('uses monthly spend for dial % in dual-envelope Monthly view', () => {
        const m = buildBudgetCardVisualMetrics({
            budgetView: 'Monthly',
            period: 'monthly',
            limit: 1752,
            spentPeriod: 336,
            spentYtd: 2088,
            annualEnvelopeLimit: 2752,
        });
        expect(m.showDualEnvelope).toBe(true);
        expect(Math.round(m.percentage)).toBe(19);
        expect(Math.round(m.annualPercentage ?? 0)).toBe(76);
        expect(m.utilizationLabel).toBe('Healthy');
        expect(m.secondaryBarValue).toBe(336);
        expect(m.secondaryBarMax).toBe(1752);
        expect(m.periodSpendCap).toBe(1752);
    });

    it('uses YTD for yearly-period rows in Monthly view', () => {
        const m = buildBudgetCardVisualMetrics({
            budgetView: 'Monthly',
            period: 'yearly',
            limit: 12000,
            spentPeriod: 500,
            spentYtd: 2000,
            annualEnvelopeLimit: 0,
        });
        expect(Math.round(m.percentage)).toBe(17);
        expect(m.showDualEnvelope).toBe(false);
    });

    it('Weekly/Daily views use YTD vs yearly cap for yearly-period rows (no false Critical)', () => {
        const weekly = buildBudgetCardVisualMetrics({
            budgetView: 'Weekly',
            period: 'yearly',
            limit: 120_000,
            spentPeriod: 60_000,
            spentYtd: 60_000,
            annualEnvelopeLimit: 0,
        });
        expect(weekly.utilizationLabel).toBe('Healthy');
        expect(Math.round(weekly.percentage)).toBe(50);
        const daily = buildBudgetCardVisualMetrics({
            budgetView: 'Daily',
            period: 'yearly',
            limit: 120_000,
            spentPeriod: 60_000,
            spentYtd: 60_000,
            annualEnvelopeLimit: 0,
        });
        expect(daily.utilizationLabel).toBe('Healthy');
    });

    it('Weekly view: dial % uses weekly cap for monthly-period budget', () => {
        const weeklyCap = 1200 / (52 / 12);
        const m = buildBudgetCardVisualMetrics({
            budgetView: 'Weekly',
            period: 'monthly',
            limit: 1200,
            spentPeriod: weeklyCap * 0.5,
            spentYtd: weeklyCap * 0.5,
            annualEnvelopeLimit: 14400,
        });
        expect(m.showDualEnvelope).toBe(false);
        expect(m.monthlyLimit).toBe(1200);
        expect(m.percentage).toBeCloseTo(50, 1);
        expect(m.periodSpendCap).toBeCloseTo(weeklyCap, 2);
    });

    it('Daily view: dial % uses daily cap for monthly-period budget', () => {
        const dailyCap = 3000 / (365 / 12);
        const m = buildBudgetCardVisualMetrics({
            budgetView: 'Daily',
            period: 'monthly',
            limit: 3000,
            spentPeriod: dailyCap,
            spentYtd: dailyCap,
            annualEnvelopeLimit: 36000,
        });
        expect(m.showDualEnvelope).toBe(false);
        expect(m.percentage).toBeCloseTo(100, 1);
        expect(m.periodSpendCap).toBeCloseTo(dailyCap, 2);
    });

    it('Yearly view: does not invent an annual cap from monthly rows', () => {
        const m = buildBudgetCardVisualMetrics({
            budgetView: 'Yearly',
            period: 'monthly',
            limit: 600,
            spentPeriod: 4000,
            spentYtd: 4000,
            annualEnvelopeLimit: 0,
        });
        expect(m.showDualEnvelope).toBe(false);
        expect(m.annualCapUnverified).toBe(true);
        expect(m.percentage).toBe(0);
    });

    it('Yearly view: yearly-period limit is not multiplied again', () => {
        const m = buildBudgetCardVisualMetrics({
            budgetView: 'Yearly',
            period: 'yearly',
            limit: 7200,
            spentPeriod: 4000,
            spentYtd: 4000,
            annualEnvelopeLimit: 0,
        });
        expect(m.primaryBarMax).toBe(7200);
        expect(Math.round(m.percentage)).toBe(Math.round((4000 / 7200) * 100));
    });
});

describe('annualEnvelopeForBudgetRow', () => {
    const b = (partial: Partial<Budget>): Budget =>
        ({
            id: 'x',
            user_id: 'u',
            category: 'Food',
            year: 2026,
            month: 4,
            limit: 100,
            period: 'monthly',
            tier: 'Optional',
            ...partial,
        }) as Budget;

    it('returns 0 for yearly-period rows (envelope N/A)', () => {
        expect(annualEnvelopeForBudgetRow('Food', 2026, [b({ period: 'yearly', limit: 12_000 })], 'yearly')).toBe(0);
    });

    it('sums all financial months in the year, not only the active view month', () => {
        const rows: Budget[] = [
            b({ id: 'm4', month: 4, limit: 300 }),
            b({ id: 'm5', month: 5, limit: 400 }),
        ];
        const viewKey = { year: 2026, month: 5 };
        const viewOnly = dedupeBudgetRowsForFinancialView(rows, viewKey, 1, 'Monthly');
        expect(viewOnly).toHaveLength(1);
        const envelopeFromViewFilter = annualEnvelopeForBudgetRow('Food', 2026, viewOnly, 'monthly', 1);
        const envelopeFromFullYear = annualEnvelopeForBudgetRow('Food', 2026, rows, 'monthly', 1);
        expect(envelopeFromFullYear).toBe(0);
        expect(envelopeFromViewFilter).toBe(0);
        expect(yearlyBudgetDisplayEvidence('Food',2026,rows).annualRecordedSar).toBe(700);
    });
});

import { monthlyAnnualBudgetDisplayEvidence } from '../services/budgetCardMetrics';
describe('independent monthly and annual card evidence',()=>{
 const rows=(monthly:number,annual:number)=>[
  {id:'monthly',category:'Food',month:1,year:2026,period:'monthly',limit:monthly},
  {id:'annual',category:'Food',month:1,year:2026,period:'yearly',limit:annual},
 ] as import('../types').Budget[];
 const evaluate=(budgetRows:import('../types').Budget[],monthRecordedSar:number|null,yearRecordedSar:number|null,evidenceComplete=true)=>monthlyAnnualBudgetDisplayEvidence({category:'Food',finKey:{year:2026,month:1},monthStartDay:1,budgets:budgetRows,monthRecordedSar,yearRecordedSar,evidenceComplete});
 it('shows both independently approved caps even when the yearly card is selected',()=>{
  expect(evaluate(rows(80,50),40,40)).toMatchObject({monthlyCapSar:80,annualCapSar:50,monthlyRemainingSar:40,annualRemainingSar:10,decision:'within'});
  expect(evaluate(rows(40,1000),45,45)).toMatchObject({decision:'over',monthlyRemainingSar:-5,annualRemainingSar:955});
  expect(evaluate(rows(80,50),40,51)).toMatchObject({decision:'over',monthlyRemainingSar:40,annualRemainingSar:-1});
 });
 it('never treats annual projection or absent cap as approved',()=>{
  expect(evaluate(rows(40,1000).slice(0,1),3,3)).toMatchObject({monthlyCapSar:40,annualCapSar:null,annualProjectionSar:480,annualRemainingSar:null,decision:'unverified'});
  expect(evaluate(rows(40,1000).slice(1),3,3)).toMatchObject({monthlyCapSar:null,monthlyRemainingSar:null,annualCapSar:1000,annualRemainingSar:997});
 });
 it('unknown or incomplete actuals retain recorded subtotal separately and no headroom',()=>{
  expect(evaluate(rows(80,50),3,3,false)).toMatchObject({monthRecordedSar:3,yearRecordedSar:3,monthlyRemainingSar:null,annualRemainingSar:null,decision:'unverified'});
  expect(evaluate(rows(80,50),null,null)).toMatchObject({monthRecordedSar:null,yearRecordedSar:null,monthlyRemainingSar:null,annualRemainingSar:null,decision:'unverified'});
  expect(evaluate(rows(80,50),3.001,3.001)).toMatchObject({monthlyRemainingSar:null,annualRemainingSar:null,decision:'unverified'});
  expect(evaluate(rows(0,0),0.01,0.01)).toMatchObject({monthlyCapSar:0,annualCapSar:0,monthlyRemainingSar:-.01,annualRemainingSar:-.01,decision:'over'});
 });
});
