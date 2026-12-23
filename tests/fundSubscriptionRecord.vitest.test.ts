import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import { fundSubscriptionRecordKey, isFundSubscriptionRecordKey, validateFundSubscriptionRecord } from '../services/fundSubscriptionRecord';
import { deltaForInvestmentTrade } from '../services/investmentBalanceDelta';
import { computePositionFieldsAfterTrade } from '../services/holdingMath';
import { buildInvestmentTradeInsertVariants } from '../services/investmentTradeInsertPayload';
import type { InvestmentTransaction } from '../types';

const input = {
  accountId: 'acc-sar', portfolioId: 'fund-pf', symbol: 'SYNTHFUND', date: '2025-05-11',
  orderRef: 'TEST-ORDER-1', quantity: 1.234567, price: 7.8912, amount: 9.74, fees: 0, transactions: [] as InvestmentTransaction[],
};
describe('statement-confirmed Saudi mutual fund subscriptions', () => {
  it('keeps exact fractional units, NAV, statement cash and separate dividend date', () => {
    expect(validateFundSubscriptionRecord(input)).toBeNull();
    const before = { quantity: 2.345678, avgCost: 7.8912, currentValue: 18.51 };
    const result = computePositionFieldsAfterTrade({existing: before, side: 'buy', quantity: input.quantity, price: input.price, opts: {preserveUnitPrice: true}});
    expect(result.quantity).toBe(3.580245);
    expect(result.avgCost).toBe(7.8912);
    expect(deltaForInvestmentTrade('dividend',9.74) + deltaForInvestmentTrade('buy',input.amount)).toBe(0);
    const key = fundSubscriptionRecordKey(input.accountId,input.portfolioId,input.orderRef);
    const row = buildInvestmentTradeInsertVariants({ ...input, type: 'buy', total: input.amount, currency: 'SAR', idempotencyKey:key })[0];
    expect(row).toMatchObject({quantity:1.234567,price:7.8912,total:9.74,date:'2025-05-11',type:'buy',idempotency_key:key});
    expect(isFundSubscriptionRecordKey(key)).toBe(true);
    expect(isFundSubscriptionRecordKey('drip|abc|SYNTHFUND')).toBe(false);
  });
  it('rejects inconsistent amount, invalid date and missing reference', () => {
    expect(validateFundSubscriptionRecord({...input, amount:9.75})).toMatch(/does not match/);
    expect(validateFundSubscriptionRecord({...input, date:'2026-02-30'})).toMatch(/valid subscription date/);
    expect(validateFundSubscriptionRecord({...input, orderRef:''})).toMatch(/reference/);
  });
  it('validates fees and rejects unsupported decimal precision rather than rounding', () => {
    expect(validateFundSubscriptionRecord({...input, fees:0.12, amount:9.86})).toBeNull();
    expect(validateFundSubscriptionRecord({...input, fees:0.12, amount:9.74})).toMatch(/does not match/);
    expect(validateFundSubscriptionRecord({...input, fees:NaN})).toMatch(/nonnegative fees/);
    expect(validateFundSubscriptionRecord({...input, fees:0.001})).toMatch(/precision/);
    expect(validateFundSubscriptionRecord({...input, price:7.89121})).toMatch(/precision/);
    expect(validateFundSubscriptionRecord({...input, quantity:1.234567001})).toMatch(/precision/);
    expect(validateFundSubscriptionRecord({...input, amount:9.7401})).toMatch(/precision/);
    expect(deltaForInvestmentTrade('dividend',9.74) + deltaForInvestmentTrade('buy',9.86)).toBeCloseTo(-0.12, 10);
  });
  it('rejects duplicate order and duplicate historical buy without a stored reference', () => {
    const row: InvestmentTransaction = { ...input, id:'existing', type:'buy', total:input.amount, currency:'SAR' };
    expect(validateFundSubscriptionRecord({...input, transactions:[row]})).toMatch(/already recorded/);
    expect(validateFundSubscriptionRecord({...input, date:'2025-05-12', transactions:[{...row,idempotencyKey:fundSubscriptionRecordKey(input.accountId,input.portfolioId,input.orderRef)}]})).toMatch(/already recorded/);
    expect(validateFundSubscriptionRecord({...input, transactions:[{...row,type:'dividend',date:'2025-05-07'}]})).toBeNull();
  });
  it('wires the actual entry point, preserves US market guard for ordinary orders, and refuses legacy replay', () => {
    const page = readFileSync('pages/Investments.tsx','utf8');
    const ctx = readFileSync('context/DataContext.tsx','utf8');
    expect(page).toContain('Record a confirmed fund subscription from a broker statement');
    expect(page).toContain("orderType === 'MARKET' && !isFundStatement");
    expect(page).toContain('idempotencyKey: fundSubscriptionRecordKey(accountId, portfolioId, fundOrderReference)');
    expect(page).toContain('NetInvestedCaption deposits={pk.depositsRecordedSAR} withdrawals={pk.totalWithdrawnSAR}');
    const caption = readFileSync('components/investments/InvestmentRoiCoverage.tsx','utf8');
    expect(caption).toContain('Recorded deposits');
    expect(ctx).toContain("(!payload.idempotency_key || !payload.portfolio_id || payload.currency !== 'SAR')) continue");
    expect(ctx).toContain('This subscription order is already recorded.');
    expect(ctx).toContain('isStatementFund ? availableBefore.SAR');
    expect(ctx).toContain("dripHolding.assetClass !== 'Mutual Fund'");
    expect(ctx).toContain("portfolio.currency !== 'SAR' || trade.currency !== 'SAR'");
    expect(page).toContain('Insufficient recorded SAR cash.');
    expect(ctx).toContain('preserveUnitPrice: isFundSubscriptionRecordKey(trade.idempotencyKey)');
  });
});
