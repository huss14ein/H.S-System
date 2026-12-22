import { describe, expect, it } from 'vitest';
import { evaluateHistoricalCashBridge, type CashBridgeSide } from '../services/reconciliation/historicalCashBridge';
const side = (cutoffBalanceMinor: number, currentBalanceMinor: number, ...amounts: number[]): CashBridgeSide => ({ cutoffBalanceMinor, currentBalanceMinor, subsequentPosted: amounts.map((amountMinor, i) => ({ reference: `r${i}`, amountMinor })) });
const check = (statement: CashBridgeSide, ledger: CashBridgeSide, extra = {}) => evaluateHistoricalCashBridge({ cutoff: '2026-11-20', currentCutoff: '2026-12-21', statement, ledger, statementComplete: true, ledgerComplete: true, ...extra });
describe('historical cash cutoff bridge (no writes)', () => {
  it('matched subsequent debit is not a historical difference', () => expect(check(side(10000, 7500, -2500), side(10000, 7500, -2500))).toEqual({ ok: true, historicalGapMinor: 0, currentGapMinor: 0, laterGapMinor: 0 }));
  it('matched subsequent deposit is not a historical difference', () => expect(check(side(10000, 12000, 2000), side(10000, 12000, 2000))).toEqual({ ok: true, historicalGapMinor: 0, currentGapMinor: 0, laterGapMinor: 0 }));
  it('separates historic gap from actual current gap; never turns it into a cash plug', () => expect(check(side(10000, 12000, 2000), side(5000, 11900, 6900))).toEqual({ ok: true, historicalGapMinor: 5000, currentGapMinor: 100, laterGapMinor: -4900 }));
  it('allows credit accounts negative balances', () => expect(check(side(-5000, -2000, 3000), side(-5000, -2000, 3000))).toMatchObject({ ok: true, currentGapMinor: 0 }));
  it('blocks mismatched closing anchor', () => expect(check(side(10000, 12001, 2000), side(10000, 12000, 2000))).toMatchObject({ ok: false }));
  it('blocks an incomplete interval even if the net is zero', () => expect(check(side(10000, 10000), side(10000, 10000), { statementComplete: false })).toMatchObject({ ok: false }));
  it('blocks duplicate references rather than silently counting twice', () => expect(check({...side(10000, 14000, 2000, 2000), subsequentPosted: [{ reference: 'same', amountMinor: 2000 }, { reference: 'same', amountMinor: 2000 }]}, side(10000, 14000, 2000, 2000))).toMatchObject({ ok: false }));
  it('blocks an invalid calendar date', () => expect(check(side(10000, 10000), side(10000, 10000), { cutoff: '2026-11-31' })).toMatchObject({ ok: false }));
  it('blocks same-day and future cutoffs', () => expect(check(side(10000, 10000), side(10000, 10000), { cutoff: '2026-12-21' })).toMatchObject({ ok: false }));
  it('rejects fractional minor units', () => expect(check(side(10000, 10000.1, 0.1), side(10000, 10000))).toMatchObject({ ok: false }));
});
