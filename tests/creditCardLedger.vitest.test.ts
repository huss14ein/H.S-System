import { describe, expect, it } from 'vitest';
import {
  aggregateCreditCardStatementActivity,
  estimateMinimumCardPaymentDue,
  estimateMinimumDueSar,
  resolveCreditCardAmountDue,
} from '../services/creditCardLedger';
import type { Account, Liability, Transaction } from '../types';

describe('creditCardLedger', () => {
  it('aggregates purchases, transfer payments, interest, and refunds in-range', () => {
    const txs: Transaction[] = [
      { id: '1', date: '2026-05-02', amount: -100, type: 'expense', category: 'Food', accountId: 'cc' } as Transaction,
      { id: '2', date: '2026-05-03', amount: 50, type: 'income', category: 'Transfer', accountId: 'cc', transferRole: 'principal_in' } as Transaction,
      { id: '3', date: '2026-05-04', amount: -10, type: 'expense', category: 'Interest', accountId: 'cc' } as Transaction,
      { id: '4', date: '2026-05-05', amount: 20, type: 'income', category: 'Refund', accountId: 'cc' } as Transaction,
    ];
    const a = aggregateCreditCardStatementActivity(txs, 'cc', '2026-05-01', '2026-05-31');
    expect(a.purchaseFlow).toBe(-100);
    expect(a.paymentPrincipalIn).toBe(50);
    expect(a.interestAndFees).toBe(10);
    expect(a.refundFlow).toBe(20);
  });

  it('excludes balance reconciliations and opening balances from card activity in both directions', () => {
    const txs = [
      { id:'a', date:'2026-04-15', amount:-1273.19, type:'expense', category:'Reconciliation Adjustment', accountId:'cc' },
      { id:'b', date:'2026-04-15', amount:57.24, type:'income', category:'Reconciliation Adjustment', accountId:'cc' },
      { id:'c', date:'2026-04-15', amount:-500, type:'expense', category:'Opening Balance', accountId:'cc' },
      { id:'d', date:'2026-04-15', amount:-115.72, type:'expense', category:'Food', accountId:'cc' },
      { id:'e', date:'2026-04-15', amount:25, type:'income', category:'Transfer', accountId:'cc', transferRole:'principal_in' },
    ] as Transaction[];
    expect(aggregateCreditCardStatementActivity(txs, 'cc', '2026-04-01', '2026-04-30')).toEqual({ purchaseFlow:-115.72, refundFlow:0, paymentPrincipalIn:25, interestAndFees:0 });
  });

  it('estimateMinimumCardPaymentDue uses issuer-style SAR floor and 1%', () => {
    expect(estimateMinimumCardPaymentDue(0, 'SAR')).toBe(25);
    expect(estimateMinimumCardPaymentDue(5000, 'SAR')).toBe(50);
    expect(estimateMinimumDueSar(0)).toBe(25);
    expect(estimateMinimumDueSar(5000)).toBe(50);
  });

  it('estimateMinimumCardPaymentDue uses small USD floor so 1% is not drowned out', () => {
    expect(estimateMinimumCardPaymentDue(100, 'USD')).toBe(1);
    expect(estimateMinimumCardPaymentDue(0, 'USD')).toBe(1);
    expect(estimateMinimumCardPaymentDue(5000, 'USD')).toBe(50);
  });

  it('resolveCreditCardAmountDue prefers account ledger debt; ignores positive liability', () => {
    const account = { id: 'cc', name: 'Visa', type: 'Credit', balance: -360, currency: 'SAR' } as Account;
    expect(resolveCreditCardAmountDue(account)).toBe(360);
    // Drift: liability higher than ledger — pay the card ledger, not the liability figure
    expect(resolveCreditCardAmountDue(account, { id: 'l1', name: 'Visa', type: 'Credit Card', amount: -400 } as Liability)).toBe(360);
    // Positive liability (credit balance) is not amount due
    expect(resolveCreditCardAmountDue({ ...account, balance: 0 }, { id: 'l1', name: 'Visa', type: 'Credit Card', amount: 50 } as Liability)).toBe(0);
    // Fallback when account flat but liability still debt
    expect(resolveCreditCardAmountDue({ ...account, balance: 0 }, { id: 'l1', name: 'Visa', type: 'Credit Card', amount: -200 } as Liability)).toBe(200);
    expect(resolveCreditCardAmountDue(undefined)).toBe(0);
  });
});
