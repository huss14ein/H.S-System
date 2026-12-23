/**
 * Headline ROI must measure growth on money still in the platform:
 * net invested = deposits − withdrawals (when deposit history exists).
 * Cost-basis + idle cash is a floor only when deposits were never recorded.
 */
import { describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import type { Account, FinancialData, Holding, InvestmentPortfolio, InvestmentTransaction } from '../types';
import {
  computeHeadlinePersonalInvestmentRoiDecimal,
  computePersonalInvestmentKpiBreakdown,
  formatInvestmentAgeLabel,
  investmentAgeDaysFromYmd,
  resolveHeadlinePlatformNetCapitalSar,
  safeCapitalDepositYmd,
} from '../services/investmentKpiCore';
import {
  computePlatformCardMetrics,
  computePortfolioMetricsBundle,
  presentScopedInvestmentGrowth,
} from '../services/investmentPlatformCardMetrics';
import { computeDashboardKpiSnapshot } from '../services/dashboardKpiSnapshot';
import { computeCanonicalFinancialMetrics } from '../services/canonicalFinancialMetrics';
import {
  buildInvestmentsHeadlineKpiRow,
  headlineKpiMathIsConsistent,
  presentHeadlineInvestmentGrowth,
} from '../services/extendedMetricsPresentation';
import { holdingValueEvidenceInBookCurrency, holdingMarkCutoffComparison } from '../utils/holdingValuation';
import { clearFxMapMemoryCacheForTests, recordSarPerUsdForCalendarDay } from '../services/fxDailySeries';
const read = (rel: string) => readFileSync(join(process.cwd(), rel), 'utf8');

const SAR_PER_USD = 3.75;
const PLATFORM_ID = 'platform-inv-1';

function baseAccount(): Account {
  return {
    id: PLATFORM_ID,
    name: 'Investment platform',
    type: 'Investment',
    balance: 0,
  } as Account;
}

function basePortfolio(overrides: Partial<InvestmentPortfolio> = {}): InvestmentPortfolio {
  return {
    id: 'pf-sar-1',
    name: 'Tadawul',
    accountId: PLATFORM_ID,
    currency: 'SAR',
    holdings: [],
    ...overrides,
  };
}

function tx(
  partial: Partial<InvestmentTransaction> & Pick<InvestmentTransaction, 'id' | 'type' | 'total'>,
): InvestmentTransaction {
  return {
    accountId: PLATFORM_ID,
    date: '2025-01-15',
    symbol: 'CASH',
    quantity: 0,
    price: 0,
    currency: 'SAR',
    ...partial,
  } as InvestmentTransaction;
}

function holding(avgCost: number, qty: number, mark: number): Holding {
  return {
    id: 'h1',
    symbol: '2222.SR',
    quantity: qty,
    avgCost,
    currentValue: mark * qty,
    priceUpdatedAt: '2026-12-21T21:00:00Z',
    zakahClass: 'Zakatable',
    realizedPnL: 0,
    assetClass: 'Stock',
  };
}

function dataWith(args: {
  holdings?: Holding[];
  transactions?: InvestmentTransaction[];
}): FinancialData {
  const portfolio = basePortfolio({ holdings: args.holdings ?? [] });
  const account = baseAccount();
  return {
    accounts: [account],
    personalAccounts: [account],
    investments: [portfolio],
    personalInvestments: [portfolio],
    investmentTransactions: args.transactions ?? [],
    transactions: [],
    budgets: [],
    goals: [],
    commodityHoldings: [],
    assets: [],
    liabilities: [],
    sukukPositions: [],
  } as unknown as FinancialData;
}

describe('headline ROI after withdrawals', () => {
  const getCashZero = () => ({ SAR: 0, USD: 0 });

  it('resolveHeadlinePlatformNetCapitalSar uses deposits − withdrawals, not cost-basis floor', () => {
    const depositsPath = resolveHeadlinePlatformNetCapitalSar({
      capitalSource: 'deposits',
      ledgerNetCapitalSar: 50_000,
      economicDeployedSar: 70_000,
    });
    expect(depositsPath.platformNetSar).toBe(50_000);
    expect(depositsPath.economicFloorApplied).toBe(false);

    const missingDeposits = resolveHeadlinePlatformNetCapitalSar({
      capitalSource: 'cost_basis_fallback',
      ledgerNetCapitalSar: 50_000,
      economicDeployedSar: 70_000,
    });
    expect(missingDeposits.platformNetSar).toBe(70_000);
    expect(missingDeposits.economicFloorApplied).toBe(true);
  });

  it('deposited 100k, withdrew 50k, remaining book 70k → ROI uses 50k net invested', () => {
    const financial = dataWith({
      holdings: [holding(700, 100, 800)],
      transactions: [
        tx({ id: 'd1', type: 'deposit', total: 100_000, date: '2024-08-13' }),
        tx({ id: 'w1', type: 'withdrawal', total: 50_000, date: '2025-06-01' }),
      ],
    });
    const getCash = () => ({ SAR: 0, USD: 0 });
    const prices = { '2222.SR': { price: 800 } };

    const breakdown = computePersonalInvestmentKpiBreakdown(financial, SAR_PER_USD, getCash);
    expect(breakdown.capitalSource).toBe('deposits');
    expect(breakdown.depositsRecordedSar).toBeCloseTo(100_000, 5);
    expect(breakdown.totalWithdrawnSar).toBeCloseTo(50_000, 5);
    expect(breakdown.netCapitalSar).toBeCloseTo(50_000, 5);
    expect(breakdown.holdingsCostBasisSar).toBeCloseTo(70_000, 5);
    expect(breakdown.firstCapitalDepositYmd).toBe('2024-08-13');

    const headline = computeHeadlinePersonalInvestmentRoiDecimal(financial, SAR_PER_USD, getCash, prices);
    expect(headline.economicFloorApplied).toBe(false);
    expect(headline.ledgerPlatformNetCapitalSar).toBeCloseTo(50_000, 5);
    expect(headline.netCapitalSar).toBeCloseTo(50_000, 5);
    expect(headline.totalExposureSar).toBeCloseTo(80_000, 0);
    expect(headline.totalGainLossSar).toBeCloseTo(30_000, 0);
    expect(headline.roi).toBeCloseTo(30_000 / 50_000, 8);
    expect(headline.principalFullyRecovered).toBe(false);
    expect(headlineKpiMathIsConsistent(headline)).toBe(true);

    const dashboard = computeDashboardKpiSnapshot(financial, SAR_PER_USD, getCash, prices);
    expect(dashboard?.roi).toBeCloseTo(headline.roi, 8);
    expect(dashboard?.headlineInvestmentExposure?.netCapitalSar).toBeCloseTo(50_000, 5);

    const metrics = computeCanonicalFinancialMetrics({
      data: financial,
      exchangeRate: SAR_PER_USD,
      getAvailableCashForAccount: getCash,
      simulatedPrices: prices,
    });
    const row = buildInvestmentsHeadlineKpiRow(metrics);
    expect(row).not.toBeNull();
    expect(row!.netInvestedSar).toBeCloseTo(50_000, 5);
    expect(row!.totalValue).toBeCloseTo(80_000, 0);
    expect(row!.totalGainLoss).toBeCloseTo(30_000, 0);
    expect(row!.roi).toBeCloseTo(60, 5);
    expect(row!.depositsRecordedSar).toBeCloseTo(100_000, 5);
    expect(row!.totalWithdrawnSar).toBeCloseTo(50_000, 5);
  });

  it('broker-cash reconcile withdrawal does not reduce economic net invested', () => {
    const financial = dataWith({
      holdings: [holding(100, 10, 100)],
      transactions: [
        tx({ id: 'd1', type: 'deposit', total: 10_000, date: '2025-01-01' }),
        tx({
          id: 'r1',
          type: 'withdrawal',
          total: 4_000,
          date: '2025-02-01',
          note: 'reconciliation:reconcile_balance:cash',
        }),
      ],
    });
    const headline = computeHeadlinePersonalInvestmentRoiDecimal(
      financial,
      SAR_PER_USD,
      () => ({ SAR: 0, USD: 0 }),
      { '2222.SR': { price: 100 } },
    );
    expect(headline.depositsRecordedSar).toBeCloseTo(10_000, 5);
    expect(headline.totalWithdrawnSar).toBeCloseTo(0, 5);
    expect(headline.netCapitalSar).toBeCloseTo(10_000, 5);
  });

  it('keeps cost-basis capital when deposit history is empty', () => {
    const financial = dataWith({
      holdings: [holding(700, 100, 800)],
      transactions: [],
    });
    const headline = computeHeadlinePersonalInvestmentRoiDecimal(
      financial,
      SAR_PER_USD,
      getCashZero,
      { '2222.SR': { price: 800 } },
    );
    expect(headline.capitalSource).toBe('cost_basis_fallback');
    expect(headline.netCapitalSar).toBeCloseTo(70_000, 5);
    expect(headline.netCapitalSar).toBeGreaterThanOrEqual(headline.economicDeployedPlatformSar - 1e-9);
    expect(headline.totalGainLossSar).toBeCloseTo(10_000, 0);
    expect(headline.roi).toBeCloseTo(10_000 / 70_000, 8);
  });

  it('floors incomplete buy history (no deposits) at cost basis + cash', () => {
    const financial = dataWith({
      holdings: [holding(700, 100, 800)],
      transactions: [tx({ id: 'b1', type: 'buy', symbol: '2222.SR', quantity: 100, price: 200, total: 20_000 })],
    });
    const breakdown = computePersonalInvestmentKpiBreakdown(financial, SAR_PER_USD, getCashZero);
    expect(breakdown.capitalSource).toBe('ledger_inferred');
    // Hybrid net already applies the incomplete-books cost floor (same as headline).
    expect(breakdown.netCapitalSar).toBeCloseTo(70_000, 5);

    const headline = computeHeadlinePersonalInvestmentRoiDecimal(
      financial,
      SAR_PER_USD,
      getCashZero,
      { '2222.SR': { price: 800 } },
    );
    expect(headline.economicFloorApplied).toBe(true);
    expect(headline.netCapitalSar).toBeCloseTo(70_000, 5);
    expect(headline.roi).toBeCloseTo(10_000 / 70_000, 8);
  });

  it('principal fully withdrawn with leftover value is recovered profit, not 0% on a floored book', () => {
    const financial = dataWith({
      holdings: [holding(150, 100, 200)],
      transactions: [
        tx({ id: 'd1', type: 'deposit', total: 20_000, date: '2024-01-01' }),
        tx({ id: 'w1', type: 'withdrawal', total: 20_000, date: '2025-12-01' }),
      ],
    });
    const headline = computeHeadlinePersonalInvestmentRoiDecimal(
      financial,
      SAR_PER_USD,
      getCashZero,
      { '2222.SR': { price: 200 } },
    );
    expect(headline.capitalSource).toBe('deposits');
    expect(headline.netCapitalSar).toBe(0);
    expect(headline.principalFullyRecovered).toBe(true);
    expect(headline.totalExposureSar).toBeCloseTo(20_000, 0);
    expect(headline.totalGainLossSar).toBeCloseTo(20_000, 0);
    expect(headlineKpiMathIsConsistent(headline)).toBe(true);
  });

  it('preserves excess withdrawals and reports undefined ROI rather than 0%', () => {
    const financial = dataWith({holdings: [holding(20, 10, 30)], transactions: [
      tx({ id: 'd1', type: 'deposit', total: 1000 }),
      tx({ id: 'w1', type: 'withdrawal', total: 1250 }),
    ]});
    const headline = computeHeadlinePersonalInvestmentRoiDecimal(financial, SAR_PER_USD, getCashZero);
    expect(headline.netCapitalSar).toBe(-250);
    expect(headline.totalGainLossSar).toBe(550);
    expect(headline.roiDecimal).toBeNull();
    expect(presentHeadlineInvestmentGrowth(headline)?.valueDisplay).toBe('N/A');
    expect(headlineKpiMathIsConsistent(headline)).toBe(true);
    const card = computePlatformCardMetrics({
      portfolios: financial.investments, transactions: financial.investmentTransactions,
      accounts: financial.accounts, allInvestments: financial.investments,
      sarPerUsd: SAR_PER_USD, availableCashByCurrency: getCashZero(), simulatedPrices: {},
      platformCurrency: 'SAR',
    });
    expect(card.netCapitalSAR).toBe(-250);
    expect(card.totalGainLossSAR).toBe(550);
    expect(card.roiPct).toBeNull();
    expect(presentScopedInvestmentGrowth(card).roiDisplay).toBe('N/A');
  });

  it('sums signed capital across funded siblings before calculating platform ROI', () => {
    const a = basePortfolio({id:'a',holdings:[holding(20,10,30)]});
    const b = basePortfolio({id:'b',holdings:[holding(50,10,55)]});
    const financial = dataWith({transactions:[
      tx({id:'a1',type:'deposit',total:1000,portfolioId:'a'}),
      tx({id:'a2',type:'withdrawal',total:1250,portfolioId:'a'}),
      tx({id:'b1',type:'deposit',total:500,portfolioId:'b'}),
    ]});
    financial.investments=[a,b];
    (financial as FinancialData & {personalInvestments:InvestmentPortfolio[]}).personalInvestments=[a,b];
    const h=computeHeadlinePersonalInvestmentRoiDecimal(financial,SAR_PER_USD,getCashZero);
    expect(h.netCapitalSar).toBe(250);
    expect(h.totalExposureSar).toBe(850);
    expect(h.totalGainLossSar).toBe(600);
    expect(h.roiDecimal).toBeCloseTo(2.4,8);
  });

  it('marks cost-only holdings and undated stored valuations unavailable instead of claiming ROI', () => {
    const h = {...holding(100,10,100),currentValue:0,priceUpdatedAt:undefined};
    const financial = dataWith({holdings:[h],transactions:[tx({id:'d1',type:'deposit',total:1000})]});
    const r=computeHeadlinePersonalInvestmentRoiDecimal(financial,SAR_PER_USD,getCashZero);
    expect(r.roiQuality).toBe('incomplete');
    expect(r.roiDecimal).toBeNull();
    expect(presentHeadlineInvestmentGrowth(r)?.growthSar).toBeNull();
    expect(holdingValueEvidenceInBookCurrency(h,'SAR',{},SAR_PER_USD).provenance).toBe('cost_fallback');
    h.currentValue=1200;
    expect(computeHeadlinePersonalInvestmentRoiDecimal(financial,SAR_PER_USD,getCashZero).roiQuality).toBe('incomplete');
  });
  it('distinguishes last recorded dated marks from current quote input and never claims verified cutoff', () => {
    const h=holding(100,10,120);
    const cutoff='2026-12-21T21:00:00Z';
    const evidence=holdingValueEvidenceInBookCurrency(h,'SAR',{},SAR_PER_USD);
    expect(evidence.provenance).toBe('stored_value');
    expect(holdingMarkCutoffComparison(evidence.observedAt,cutoff)).toBe('same_cutoff');
    expect(holdingMarkCutoffComparison(evidence.observedAt,'2026-12-22T21:00:00Z')).toBe('different_cutoff');
    const priceMap={'2222.SR':{price:121}};
    const quote=holdingValueEvidenceInBookCurrency(h,'SAR',priceMap,SAR_PER_USD);
    expect(quote.provenance).toBe('quote_map');
    expect(holdingMarkCutoffComparison(quote.observedAt,cutoff)).toBe('unknown');
    const data=dataWith({holdings:[h],transactions:[tx({id:'d1',type:'deposit',total:500})]});
    const partial=computeHeadlinePersonalInvestmentRoiDecimal(data,SAR_PER_USD,getCashZero,priceMap);
    expect(partial.capitalSource).toBe('deposits');
    expect(partial.roiQuality).toBe('estimated'); // a deposit row is not proof of complete history
    expect(presentHeadlineInvestmentGrowth(partial)?.valueDisplay).toMatch(/^~/);
    const manual={...h,holdingType:'manual_fund'};
    expect(holdingValueEvidenceInBookCurrency(manual,'SAR',priceMap,SAR_PER_USD).provenance).toBe('stored_value');
  });
  it('labels shared-sleeve weighted, untagged cashflows estimates', () => {
    const a=basePortfolio({id:'a',holdings:[holding(100,10,110)]});
    const b=basePortfolio({id:'b',holdings:[holding(100,5,110)]});
    const m=computePortfolioMetricsBundle({siblingPortfolios:[a,b],transactions:[tx({id:'d1',type:'deposit',total:1500})],accounts:[baseAccount()],allInvestments:[a,b],sarPerUsd:SAR_PER_USD,simulatedPrices:{},accountAvailableCashByCurrency:{SAR:100,USD:0}});
    expect([...m.metricsByPortfolioId.values()].every(p=>p.roiQuality==='estimated' && p.roiQualityReason?.includes('shared cash'))).toBe(true);
  });

  it('flags direct Sukuk incomplete and commodity-only history as estimated', () => {
    const financial = dataWith({transactions: [tx({id:'d1',type:'deposit',total:1000})]});
    financial.sukukPositions = [{id:'s1', name:'Contract', investmentAccountId:PLATFORM_ID, currency:'SAR',
      faceValue:1000, outstandingPrincipal:600, purchasePrice:1000, status:'active', issueDate:'2025-01-01',
      maturityDate:'2027-01-01'}];
    const h = computeHeadlinePersonalInvestmentRoiDecimal(financial,SAR_PER_USD,()=>({SAR:400,USD:0}));
    expect(h.roiQuality).toBe('incomplete');
    expect(h.roiDecimal).toBeNull();
    expect(presentHeadlineInvestmentGrowth(h)?.valueDisplay).toBe('N/A (incomplete)');
    financial.sukukPositions = [];
    financial.commodityHoldings = [{id:'c1',name:'Gold',symbol:'XAU_GRAM_24K',quantity:1,unit:'gram',purchaseValue:1000,currentValue:1200,zakahClass:'Zakatable'}];
    const c=computeHeadlinePersonalInvestmentRoiDecimal(financial,SAR_PER_USD,getCashZero);
    expect(c.roiQuality).toBe('estimated');
    expect(presentHeadlineInvestmentGrowth(c)?.valueDisplay).toMatch(/^~/);
  });

  it('formats investment age from first deposit', () => {
    expect(investmentAgeDaysFromYmd('2026-08-13', '2026-08-13')).toBe(0);
    expect(formatInvestmentAgeLabel(0)).toBe('Started today');
    expect(formatInvestmentAgeLabel(1)).toBe('1 day invested');
    expect(formatInvestmentAgeLabel(45)).toBe('1 month invested');
    expect(formatInvestmentAgeLabel(400)).toBe('1y 1mo invested');
  });

  it('rejects non-calendar deposit dates (XSS / injection)', () => {
    expect(safeCapitalDepositYmd('2024-01-01<script>')).toBe('2024-01-01');
    expect(safeCapitalDepositYmd('javascript:alert(1)')).toBeNull();
    expect(safeCapitalDepositYmd('2024-1-1')).toBeNull();
    expect(safeCapitalDepositYmd('<img src=x onerror=alert(1)>')).toBeNull();
  });

  it('retains an actual positive net capital below 1 SAR', () => {
    const financial = dataWith({
      holdings: [holding(150, 100, 200)],
      transactions: [
        tx({ id: 'd1', type: 'deposit', total: 20_000, date: '2024-01-01' }),
        tx({ id: 'w1', type: 'withdrawal', total: 19_999.6, date: '2025-12-01' }),
      ],
    });
    const headline = computeHeadlinePersonalInvestmentRoiDecimal(
      financial,
      SAR_PER_USD,
      getCashZero,
      { '2222.SR': { price: 200 } },
    );
    expect(headline.principalFullyRecovered).toBe(false);
    expect(headline.netCapitalSar).toBeCloseTo(0.4, 8);
    expect(headline.roiDecimal).toBeCloseTo(19999.6 / 0.4, 4);
    const presented = presentHeadlineInvestmentGrowth(headline);
    expect(presented?.valueDisplay).toMatch(/%$/);
    expect(presented?.firstCapitalDepositYmd).toBe('2024-01-01');
  });
});

describe('platform and portfolio ROI after withdrawals', () => {
  it('platform card uses deposits − withdrawals, growth amount, and first-deposit age', () => {
    const portfolio = basePortfolio({ holdings: [holding(700, 100, 800)] });
    const account = baseAccount();
    const m = computePlatformCardMetrics({
      portfolios: [portfolio],
      transactions: [
        tx({ id: 'd1', type: 'deposit', total: 100_000, date: '2024-08-13' }),
        tx({ id: 'w1', type: 'withdrawal', total: 50_000, date: '2025-06-01' }),
      ],
      accounts: [account],
      allInvestments: [portfolio],
      sarPerUsd: SAR_PER_USD,
      availableCashByCurrency: { SAR: 0, USD: 0 },
      simulatedPrices: { '2222.SR': { price: 800 } },
      platformCurrency: 'SAR',
    });
    expect(m.totalInvestedSAR).toBeCloseTo(100_000, 5);
    expect(m.totalWithdrawnSAR).toBeCloseTo(50_000, 5);
    expect(m.netCapitalSAR).toBeCloseTo(50_000, 5);
    expect(m.totalValueInSAR).toBeCloseTo(80_000, 0);
    expect(m.totalGainLossSAR).toBeCloseTo(30_000, 0);
    expect(m.roi).toBeCloseTo(60, 5);
    expect(m.firstCapitalDepositYmd).toBe('2024-08-13');
    expect(m.investmentAgeDays).toBe(investmentAgeDaysFromYmd('2024-08-13'));
    const presented = presentScopedInvestmentGrowth(m);
    expect(presented.statusLabel).toBe('Ledger-based estimate');
    expect(presented.growthSar).toBeCloseTo(30_000, 0);
    expect(presented.ageLabel).toBe(formatInvestmentAgeLabel(m.investmentAgeDays));
  });

  it('platform card deposits use transaction-dated FX when datedFxData is set', () => {
    clearFxMapMemoryCacheForTests();
    const mem: Record<string, string> = {};
    (globalThis as unknown as { localStorage: Storage }).localStorage = {
      getItem: (k: string) => (k in mem ? mem[k]! : null),
      setItem: (k: string, v: string) => {
        mem[k] = v;
      },
      removeItem: (k: string) => {
        delete mem[k];
      },
      clear: () => {
        Object.keys(mem).forEach((k) => delete mem[k]);
      },
      key: (i: number) => Object.keys(mem)[i] ?? null,
      get length() {
        return Object.keys(mem).length;
      },
    } as Storage;
    try {
      recordSarPerUsdForCalendarDay('2024-03-01', 3.5);
      const account = {
        ...baseAccount(),
        currency: 'USD',
      } as Account;
      const portfolio = basePortfolio({
        currency: 'USD',
        holdings: [
          {
            id: 'h-usd',
            symbol: 'AAPL',
            quantity: 10,
            avgCost: 100,
            currentValue: 1200,
            zakahClass: 'Zakatable',
            realizedPnL: 0,
            assetClass: 'Stock',
          },
        ],
      });
      const deposit = tx({
        id: 'd-usd',
        type: 'deposit',
        total: 1_000,
        date: '2024-03-01',
        currency: 'USD',
      });
      const data = {
        accounts: [account],
        investments: [portfolio],
        investmentTransactions: [deposit],
        settings: { riskProfile: 'Moderate', budgetThreshold: 90, driftThreshold: 5, enableEmails: true, goldPrice: 275 },
      } as FinancialData;
      const spotOnly = computePlatformCardMetrics({
        portfolios: [portfolio],
        transactions: [deposit],
        accounts: [account],
        allInvestments: [portfolio],
        sarPerUsd: SAR_PER_USD,
        availableCashByCurrency: { SAR: 0, USD: 0 },
        simulatedPrices: { AAPL: { price: 120 } },
        platformCurrency: 'USD',
      });
      const dated = computePlatformCardMetrics({
        portfolios: [portfolio],
        transactions: [deposit],
        accounts: [account],
        allInvestments: [portfolio],
        sarPerUsd: SAR_PER_USD,
        availableCashByCurrency: { SAR: 0, USD: 0 },
        simulatedPrices: { AAPL: { price: 120 } },
        platformCurrency: 'USD',
        datedFxData: data,
      });
      expect(spotOnly.totalInvestedSAR).toBeCloseTo(1_000 * SAR_PER_USD, 5);
      expect(dated.totalInvestedSAR).toBeCloseTo(1_000 * 3.5, 5);
      expect(dated.totalInvestedSAR).not.toBeCloseTo(spotOnly.totalInvestedSAR, 5);
    } finally {
      clearFxMapMemoryCacheForTests();
      delete (globalThis as unknown as { localStorage?: Storage }).localStorage;
    }
  });

  it('each of two portfolios uses deposits − withdrawals (not qty × avg cost)', () => {
    const p1 = basePortfolio({
      id: 'pf-a',
      name: 'A',
      holdings: [holding(100, 100, 160)],
    });
    const p2: InvestmentPortfolio = {
      ...basePortfolio({ id: 'pf-b', name: 'B' }),
      holdings: [
        {
          id: 'h2',
          symbol: '1120.SR',
          quantity: 50,
          avgCost: 200,
          currentValue: 12_000,
          zakahClass: 'Zakatable',
          realizedPnL: 0,
          assetClass: 'Stock',
        },
      ],
    };
    const account = baseAccount();
    const bundle = computePortfolioMetricsBundle({
      siblingPortfolios: [p1, p2],
      transactions: [
        tx({ id: 'd-a', type: 'deposit', total: 20_000, date: '2024-01-01', portfolioId: 'pf-a' }),
        tx({ id: 'w-a', type: 'withdrawal', total: 8_000, date: '2025-01-01', portfolioId: 'pf-a' }),
        tx({ id: 'd-b', type: 'deposit', total: 10_000, date: '2024-06-01', portfolioId: 'pf-b' }),
      ],
      accounts: [account],
      allInvestments: [p1, p2],
      sarPerUsd: SAR_PER_USD,
      simulatedPrices: { '2222.SR': { price: 160 }, '1120.SR': { price: 240 } },
      accountAvailableCashByCurrency: { SAR: 0, USD: 0 },
    });
    const a = bundle.metricsByPortfolioId.get('pf-a')!;
    const b = bundle.metricsByPortfolioId.get('pf-b')!;
    expect(a.netCapitalSAR).toBeCloseTo(12_000, 5);
    expect(a.totalValueInSAR).toBeCloseTo(16_000, 0);
    expect(a.totalGainLossSAR).toBeCloseTo(4_000, 0);
    expect(a.roi).toBeCloseTo((4_000 / 12_000) * 100, 5);
    expect(a.firstCapitalDepositYmd).toBe('2024-01-01');
    expect(b.netCapitalSAR).toBeCloseTo(10_000, 5);
    expect(b.totalValueInSAR).toBeCloseTo(12_000, 0);
    expect(b.totalGainLossSAR).toBeCloseTo(2_000, 0);
    expect(b.roi).toBeCloseTo(20, 5);
    expect(presentScopedInvestmentGrowth(a).statusLabel).toBe('Ledger-based estimate');
    expect(presentScopedInvestmentGrowth(b).statusLabel).toBe('Ledger-based estimate');
  });

  it('idle cash share is not counted as a loss on a multi-portfolio platform', () => {
    const p1 = basePortfolio({
      id: 'pf-a',
      holdings: [{ ...holding(10, 40, 10), id: 'ha', symbol: 'AAA.SR', currentValue: 400 }],
    });
    const p2 = basePortfolio({
      id: 'pf-b',
      holdings: [{ ...holding(10, 40, 10), id: 'hb', symbol: 'BBB.SR', currentValue: 400 }],
    });
    const bundle = computePortfolioMetricsBundle({
      siblingPortfolios: [p1, p2],
      transactions: [tx({ id: 'd1', type: 'deposit', total: 1_000, date: '2025-01-01' })],
      accounts: [baseAccount()],
      allInvestments: [p1, p2],
      sarPerUsd: SAR_PER_USD,
      simulatedPrices: {},
      accountAvailableCashByCurrency: { SAR: 200, USD: 0 },
    });
    const a = bundle.metricsByPortfolioId.get('pf-a')!;
    const b = bundle.metricsByPortfolioId.get('pf-b')!;
    expect(a.netCapitalSAR).toBeCloseTo(500, 5);
    expect(b.netCapitalSAR).toBeCloseTo(500, 5);
    expect(a.totalValueInSAR).toBeCloseTo(500, 5);
    expect(b.totalValueInSAR).toBeCloseTo(500, 5);
    expect(a.totalGainLossSAR).toBeCloseTo(0, 5);
    expect(b.totalGainLossSAR).toBeCloseTo(0, 5);
  });

  it('mixed siblings: funded portfolio deposits + incomplete cost floor (not deposits-only net)', () => {
    const awaed = basePortfolio({
      id: 'pf-awaed',
      name: 'Awaed',
      holdings: [holding(100, 100, 160)],
    });
    const other = basePortfolio({
      id: 'pf-other',
      name: 'Other',
      holdings: [
        {
          id: 'h2',
          symbol: '1120.SR',
          quantity: 200,
          avgCost: 200,
          currentValue: 50_000,
          zakahClass: 'Zakatable',
          realizedPnL: 0,
          assetClass: 'Stock',
        },
      ],
    });
    const account = baseAccount();
    const prices = { '2222.SR': { price: 160 }, '1120.SR': { price: 250 } };
    const financial = {
      accounts: [account],
      personalAccounts: [account],
      investments: [awaed, other],
      personalInvestments: [awaed, other],
      investmentTransactions: [
        tx({ id: 'd-awaed', type: 'deposit', total: 20_000, date: '2024-01-01', portfolioId: 'pf-awaed' }),
      ],
      transactions: [],
      budgets: [],
      goals: [],
      commodityHoldings: [],
      assets: [],
      liabilities: [],
      sukukPositions: [],
    } as unknown as FinancialData;

    const bundle = computePortfolioMetricsBundle({
      siblingPortfolios: [awaed, other],
      transactions: financial.investmentTransactions as InvestmentTransaction[],
      accounts: [account],
      allInvestments: [awaed, other],
      sarPerUsd: SAR_PER_USD,
      simulatedPrices: prices,
      accountAvailableCashByCurrency: { SAR: 0, USD: 0 },
    });
    const awaedM = bundle.metricsByPortfolioId.get('pf-awaed')!;
    const otherM = bundle.metricsByPortfolioId.get('pf-other')!;
    expect(awaedM.netCapitalSAR).toBeCloseTo(20_000, 5);
    expect(otherM.depositsRecordedSAR ?? 0).toBe(0);
    expect(otherM.netCapitalSAR).toBeCloseTo(40_000, 5); // 200 qty × 200 avg

    const platform = computePlatformCardMetrics({
      portfolios: [awaed, other],
      transactions: financial.investmentTransactions as InvestmentTransaction[],
      accounts: [account],
      allInvestments: [awaed, other],
      sarPerUsd: SAR_PER_USD,
      availableCashByCurrency: { SAR: 0, USD: 0 },
      simulatedPrices: prices,
      platformCurrency: 'SAR',
    });
    // Must include incomplete sibling cost floor — not deposits-only 20k.
    expect(platform.netCapitalSAR).toBeCloseTo(60_000, 5);
    expect(platform.totalValueInSAR).toBeCloseTo(16_000 + 50_000, 0);

    const headline = computeHeadlinePersonalInvestmentRoiDecimal(
      financial,
      SAR_PER_USD,
      () => ({ SAR: 0, USD: 0 }),
      prices,
    );
    expect(headline.capitalSource).toBe('mixed');
    expect(headline.netCapitalSar).toBeCloseTo(60_000, 5);
    expect(headline.totalExposureSar).toBeCloseTo(66_000, 0);
    expect(headline.roi).toBeCloseTo(6_000 / 60_000, 8);
    expect(headline.roi).toBeLessThan(1); // not the inflated ~156% deposits-only path
  });
});

describe('ROI-after-withdrawals surface wiring', () => {
  it('Investments hub shows net invested, present value, growth, and time invested', () => {
    const page = read('pages/Investments.tsx');
    expect(page).toContain('Net invested');
    expect(page).toContain('Present value');
    expect(page).toContain('Time invested');
    expect(page).toContain('depositsRecordedSar');
    expect(page).toContain('netInvestedSar');
    expect(page).toContain('presentScopedInvestmentGrowth');
    expect(page).toContain('platformGrowth.ageLabel');
    expect(page).toContain('portfolioGrowth');
    expect(page).not.toContain('Unrealized P/L divided by total cost basis');
    expect(page).not.toContain('use position vs average cost like the holdings table');
    expect(page).not.toContain('larger of (deposits − withdrawals)');
  });

  it('headline helper does not max deposits-path capital with cost basis', () => {
    const core = read('services/investmentKpiCore.ts');
    const resolve = read('services/investmentCapitalResolve.ts');
    expect(core).toContain('resolveHeadlinePlatformNetCapitalSar');
    expect(resolve).toContain("args.capitalSource === 'deposits'");
    expect(resolve).toContain("'mixed'");
    expect(core).not.toMatch(
      /platformNetForHeadline = Math\.max\(breakdown\.netCapitalSar, economicDeployedSar\)/,
    );
  });

  it('Dashboard ROI card explains net invested', () => {
    expect(read('pages/Dashboard.tsx')).toContain('describeInvestmentNetInvested');
    expect(read('pages/Dashboard.tsx')).toContain('commodities + Sukuk');
    expect(read('pages/Dashboard.tsx')).toContain('presentHeadlineInvestmentGrowth');
    expect(read('pages/Dashboard.tsx')).toContain('investmentAgeLabel');
  });

  it('every ROI surface uses the shared growth presenter (no ad-hoc 0% on recovered principal)', () => {
    const surfaces: Array<[string, string[]]> = [
      ['pages/Dashboard.tsx', ['presentHeadlineInvestmentGrowth']],
      ['pages/Analysis.tsx', ['presentHeadlineInvestmentGrowth']],
      ['pages/WealthAnalytics.tsx', ['presentHeadlineInvestmentGrowth']],
      ['components/analytics/ExecutiveKpiGrid.tsx', ['presentHeadlineInvestmentGrowth']],
      ['services/wealthAnalyticsReportModel.ts', ['presentHeadlineInvestmentGrowth']],
      ['services/aiPersonalWealthGrounding.ts', ['presentHeadlineInvestmentGrowth', 'net invested']],
      ['services/geminiService.ts', ['Net invested (SAR)', 'Principal fully recovered']],
      ['services/metricPassportModel.ts', ['hybrid net invested']],
      ['services/reportingEngine.ts', ['Net invested after withdrawals']],
      ['pages/Investments.tsx', ['presentHeadlineInvestmentGrowth', 'principalFullyRecovered']],
      ['services/reviewPack.ts', ['presentHeadlineInvestmentGrowth', 'Net invested after withdrawals']],
      ['supabase/functions/send-weekly-digest/index.ts', ['computeWeeklyDigestInvestmentGrowth', 'Investment growth']],
      ['components/analytics/WealthAnalyticsHero.tsx', ['roiStatusLabel']],
    ];
    for (const [path, patterns] of surfaces) {
      const src = read(path);
      for (const p of patterns) {
        expect(src, `${path} missing ${p}`).toContain(p);
      }
    }
  });
});
