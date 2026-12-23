import { describe, expect, it } from 'vitest';
import type { FinancialData } from '../types';
import { getPersonalWealthData } from '../utils/wealthScope';
import { createBrokerCashSnapshotLookup } from '../services/investmentCashLedger';
import { buildCanonicalFinancialMetricsResult, buildFastCanonicalFinancialMetricsResult, overlayLiveQuoteTierOntoExtendedMetrics } from '../hooks/canonicalFinancialMetricsBundle';
import { computeDashboardKpiSnapshot } from '../services/dashboardKpiSnapshot';
import { computeWealthSummaryReportModel } from '../services/wealthSummaryReportModel';
import { reconcileDashboardVsSummaryKpis } from '../services/kpiReconciliation';
import { computePersonalPlatformsRollupSAR } from '../services/investmentPlatformCardMetrics';

function fixture(cashSAR: number, cashUSD: number): FinancialData {
  const raw = {
    accounts: [
      { id: 'checking', name:'Checking', type:'Checking', currency:'SAR', balance:1000 },
      { id: 'broker', name:'Broker', type:'Investment', currency:'SAR', balance:cashSAR },
      { id: 'usd', name:'USD Broker', type:'Investment', currency:'USD', balance:cashUSD },
      { id: 'sukuk', name:'Direct Sukuk', type:'Investment', currency:'SAR', balance:0 },
      { id: 'managed', name:'Managed', type:'Investment', currency:'SAR', balance:99999, owner:'Other' },
    ],
    investments: [
      { id:'p1', name:'Stock sleeve', accountId:'broker', currency:'USD', holdings:[{ id:'stock', symbol:'TEST', quantity:2, avgCost:40, currentValue:100, holdingType:'ticker' }]},
      { id:'p2', name:'Fund sleeve', accountId:'broker', currency:'SAR', holdings:[{ id:'fund', symbol:'FUND', quantity:1, avgCost:300, currentValue:400, holdingType:'manual_fund', priceUpdatedAt:'2026-01-01' }]},
      { id:'other', name:'Managed', accountId:'managed', currency:'SAR', owner:'Other', holdings:[{id:'managed-holding',symbol:'OTHER',quantity:1,avgCost:900,currentValue:1000,holdingType:'manual_fund'}]},
    ],
    commodityHoldings:[
      { id:'gold', symbol:'GOLD', quantity:1, purchaseValue:250,currentValue:300 },
      { id:'managed-gold',symbol:'GOLD',quantity:1,purchaseValue:100,currentValue:999,owner:'Other' },
    ],
    sukukPositions:[{ id:'s1',investmentAccountId:'sukuk',status:'active',currency:'SAR',purchasePrice:200,outstandingPrincipal:200 }],
    assets:[{id:'physical',name:'Physical',value:700}], liabilities:[{id:'debt',name:'Debt',amount:-50}],
    transactions:[], investmentTransactions:[], budgets:[],
  } as unknown as FinancialData;
  return {...raw,...getPersonalWealthData(raw)};
}

const prices = {TEST:{price:50,change:0}};
const fx=3.75;
function args(data:FinancialData) {
  return {data,exchangeRate:fx,getAvailableCashForAccount:createBrokerCashSnapshotLookup(data.accounts),debouncedPrices:prices,showHydrateBanner:false};
}
describe('canonical financial report cutoffs', () => {
  it('counts SAR and USD broker cash once, two sleeves, manual fund, commodities, direct principal and personal-only accounts', () => {
    const data=fixture(600,40);
    const input=args(data);
    const dash=computeDashboardKpiSnapshot(data,fx,input.getAvailableCashForAccount,prices)!;
    const summary=computeWealthSummaryReportModel(data,fx,input.getAvailableCashForAccount,prices);
    // 1000 bank + 600 SAR broker + 40 USD×3.75 + 2×50 USD×3.75 + 400 manual mark
    // + 300 physical gold + 200 direct Sukuk + 700 other assets - 50 debt.
    const expected=3675;
    expect(dash.netWorth).toBe(expected);
    expect(summary.financialMetricsWithEf.netWorth).toBe(expected);
    const platform=computePersonalPlatformsRollupSAR(data,fx,prices,input.getAvailableCashForAccount);
    expect(platform.subtotalSAR).toBe(600+150+375+400);
    const full=buildCanonicalFinancialMetricsResult(input);
    expect(full.headline.buckets.investments).toBe(platform.subtotalSAR+300+200);
    expect(full.breakdown.totalAssets-full.breakdown.totalDebt+full.breakdown.totalReceivable).toBe(expected);
  });

  it('does not present stale Summary when a broker balance changes before phase 2 is ready', () => {
    const previous=args(fixture(600,40));
    const next=args(fixture(0,0));
    const extended=buildCanonicalFinancialMetricsResult(previous);
    const live=buildFastCanonicalFinancialMetricsResult(next);
    expect(extended.netWorth-live.netWorth).toBe(750); // Exactly the frozen old broker cash.
    const merged=overlayLiveQuoteTierOntoExtendedMetrics(extended,live);
    expect(merged.netWorth).toBe(2925);
    expect(merged.wealthSummary).toBeNull();
    expect(merged.metricsExtendedReady).toBe(false);
    expect(merged.data).toBe(next.data);
    const refreshed=overlayLiveQuoteTierOntoExtendedMetrics(buildCanonicalFinancialMetricsResult(next),live);
    expect(refreshed.metricsExtendedReady).toBe(true);
    expect(refreshed.wealthSummary?.financialMetricsWithEf.netWorth).toBe(2925);
    const summary=refreshed.wealthSummary!;
    const dashboard=refreshed.kpiSnapshot!;
    const result=reconcileDashboardVsSummaryKpis({dashboard:{netWorth:dashboard.netWorth,monthlyPnL:dashboard.monthlyPnL,budgetVariance:dashboard.budgetVariance,roi:dashboard.roi,emergencyFundMonths:summary.financialMetricsWithEf.emergencyFundMonths},summaryMetrics:summary.financialMetricsWithEf,summaryMonthlyExtras:summary.monthlyReportFinancialKpis});
    expect(result.rows.find(r=>r.key==='netWorth')?.deltaAbs).toBe(0);
  });

  it('cash lookup is frozen rather than reading a trade accumulator or mutable account object later', () => {
    const data=fixture(600,40);
    const lookup=createBrokerCashSnapshotLookup(data.accounts);
    data.accounts.find(a=>a.id==='broker')!.balance=0;
    expect(lookup('broker')).toEqual({SAR:600,USD:0});
    expect(createBrokerCashSnapshotLookup(data.accounts)('broker')).toEqual({SAR:0,USD:0});
    expect(lookup('checking')).toEqual({SAR:0,USD:0});
  });
});
