import { rewardsExpiringWithinDays } from '../services/rewards/rewardsDomain';
import { describe, expect, it } from 'vitest';
import type { RewardsAccount, RewardsLot, RewardsTransaction, RewardsTxLink, Transaction } from '../types';
import { preflightCashbackNotice, type CashbackNotice } from '../services/rewards/cashbackNoticePlan';
import { countsAsExpenseForCashflowKpi, countsAsIncomeForCashflowKpi } from '../services/transactionFilters';

type State = Parameters<typeof preflightCashbackNotice>[0];
type Plan = Extract<ReturnType<typeof preflightCashbackNotice>, { kind: 'plan' }>;

const mockWallet: RewardsAccount = {
  id: 'test-wallet', providerName: 'Test SAR credit card rewards', rewardType: 'cash',
  fiatCurrency: 'SAR', unitLabel: 'SAR', pointsPerFiatUnit: 1, currentBalance: 0,
  linkedAccountId: 'test-card',
};
const empty = (): State => ({
  wallet: { ...mockWallet }, transactions: [], lots: [], links: [],
  accounts: [
    { id: 'test-card', name: 'Test card', type: 'Credit', balance: -200, currency: 'SAR' },
    { id: 'test-cash', name: 'Test bank', type: 'Checking', balance: 100, currency: 'SAR' },
    { id: 'other-card', name: 'Other card', type: 'Credit', balance: -300, currency: 'SAR' },
    { id: 'usd-card', name: 'USD card', type: 'Credit', balance: -300, currency: 'USD' },
  ], financialTransactions: [],
});
const earn = (ref: string, amountSar: string, effectiveDate = '2026-09-03'): CashbackNotice => ({
  kind: 'earn', confirmedWalletCredit: true, walletId: mockWallet.id, sourceReference: ref,
  effectiveDate, amountSar,
});
const redeem = (ref: string, amountSar: string, target = 'test-card'): CashbackNotice => ({
  kind: 'redeem', confirmedPostedRedemption: true, walletId: mockWallet.id, sourceReference: ref,
  effectiveDate: '2026-09-06', amountSar,
  destination: { kind: 'statement_credit', accountId: target },
});

function plan(state: State, notice: CashbackNotice): Plan {
  const r = preflightCashbackNotice(state, notice);
  if (r.kind !== 'plan') throw new Error(JSON.stringify(r));
  return r;
}

/** Synthetic commit of an entire proposed plan, not a production db transaction. */
function simulateAtomicCommit(state: State, p: Plan): State {
  const rewardId = 'reward:' + p.idempotencyKey;
  const reward: RewardsTransaction = { id: rewardId, ...p.reward };
  let lots: RewardsLot[] = state.lots.map((lot) => ({ ...lot }));
  if (p.openLot) lots.push({
    id: 'lot:' + p.idempotencyKey, accountId: state.wallet.id, earnTxId: rewardId,
    quantityRemaining: p.openLot.quantityHalalas / 100, expiresOn: p.openLot.expiresOn,
  });
  for (const d of p.lotDebits ?? []) lots = lots.map((lot) =>
    lot.id === d.lotId ? { ...lot, quantityRemaining: d.afterHalalas / 100 } : lot);
  const financialTransactions = [...state.financialTransactions];
  let accounts = [...state.accounts];
  const links: RewardsTxLink[] = [...state.links];
  const f = p.financialLeg;
  if (f) {
    const id = 'finance:' + p.idempotencyKey;
    financialTransactions.push({
      id, date: f.date, description: 'Test reward redemption', type: f.type, category: f.category,
      amount: f.deltaHalalas / 100, accountId: f.accountId, note: f.note, status: 'Approved',
    });
    accounts = accounts.map((a) => a.id === f.accountId ? {
      ...a, balance: (Math.round(a.balance * 100) + f.deltaHalalas) / 100,
    } : a);
    links.push({ id: 'link:' + p.idempotencyKey, rewardTxId: rewardId, financialTxId: id,
      linkKind: f.category === 'Rewards Statement Credit' ? 'statement_credit' : 'cash_deposit' });
  } else if (p.existingFinancialTransactionId) {
    const existing = financialTransactions.find((t) => t.id === p.existingFinancialTransactionId)!;
    links.push({ id: 'link:' + p.idempotencyKey, rewardTxId: rewardId, financialTxId: existing.id,
      linkKind: existing.category === 'Rewards Statement Credit' ? 'statement_credit' : 'cash_deposit' });
  }
  return { ...state, wallet: { ...state.wallet, currentBalance: p.walletBalanceAfterHalalas / 100 },
    transactions: [...state.transactions, reward], lots, links, accounts, financialTransactions };
}

describe('verified cashback notice preflight (isolated proposal)', () => {
  it('credits repeated daily wallet-only rewards exactly once to the halala, no cash or card legs', () => {
    const notices = [earn('ref1', '1.35'), earn('ref2', '2.60'), earn('ref3', '4.66')];
    const original = empty();
    let s = original;
    for (const n of notices) s = simulateAtomicCommit(s, plan(s, n));
    expect(s.wallet.currentBalance).toBe(8.61);
    expect(s.financialTransactions).toEqual([]);
    expect(s.accounts).toEqual(original.accounts);
    expect(s.lots.map((lot) => lot.quantityRemaining)).toEqual([1.35, 2.6, 4.66]);
    for (const n of notices) expect(preflightCashbackNotice(s, n).kind).toBe('already_posted');
  });
  it('same amount and date from distinct verified references remains distinct', () => {
    let s = empty();
    s = simulateAtomicCommit(s, plan(s, earn('event-a', '1.25')));
    s = simulateAtomicCommit(s, plan(s, earn('event-b', '1.25')));
    expect(s.wallet.currentBalance).toBe(2.5);
  });
  it('rejects missing ID, malformed amount/date, and a conflicting retry instead of minting rewards', () => {
    const s = simulateAtomicCommit(empty(), plan(empty(), earn('stable-id', '1.25')));
    for (const n of [earn('', '3.00'), earn('ref', '3.001'), earn('ref', '-3'), earn('ref', '3', '2026-02-30'),
      earn('stable-id', '1.26'), earn('stable-id', '1.25', '2026-09-04')]) {
      expect(preflightCashbackNotice(s, n).kind).toBe('blocked');
    }
  });
  it('blocks incomplete existing wallet entries and unverified opening lots', () => {
    const s = simulateAtomicCommit(empty(), plan(empty(), earn('ref', '9.00')));
    expect(preflightCashbackNotice({ ...s, lots: [] }, earn('ref', '9.00')).kind).toBe('blocked');
    expect(preflightCashbackNotice({ ...s, transactions: s.transactions.map((t) => ({ ...t, status: 'incomplete' })) },
      earn('ref', '9.00')).kind).toBe('blocked');
    expect(preflightCashbackNotice({ ...s, wallet: { ...s.wallet, currentBalance: 11 } }, earn('new', '1.00')).kind).toBe('blocked');
  });
  it('records verified card redemption once, consumes exact lots, excludes credit from cashflow KPI', () => {
    let s = empty();
    s = simulateAtomicCommit(s, plan(s, earn('r1', '45.20')));
    s = simulateAtomicCommit(s, plan(s, earn('r2', '14.90')));
    const n = redeem('r3', '50.00');
    const p = plan(s, n);
    expect(p.lotDebits?.map((d) => d.afterHalalas)).toEqual([0, 1010]);
    s = simulateAtomicCommit(s, p);
    expect(s.wallet.currentBalance).toBe(10.10);
    expect(s.accounts.find((a) => a.id === 'test-card')?.balance).toBe(-150);
    expect(s.accounts.find((a) => a.id === 'test-cash')?.balance).toBe(100);
    expect(s.financialTransactions).toHaveLength(1);
    expect(countsAsIncomeForCashflowKpi(s.financialTransactions[0])).toBe(false);
    expect(countsAsExpenseForCashflowKpi(s.financialTransactions[0])).toBe(false);
    expect(preflightCashbackNotice(s, n).kind).toBe('already_posted'); // balance is now insufficient, retry still no-op
    expect(preflightCashbackNotice(s, redeem('r3', '50.01')).kind).toBe('blocked');
  });
  it('uses actual SAR cash destination when verified, never changes the linked card', () => {
    let s = simulateAtomicCommit(empty(), plan(empty(), earn('r1', '90.00')));
    const n: CashbackNotice = { ...redeem('r2', '50.00'), destination: { kind: 'cash_deposit', accountId: 'test-cash' } } as CashbackNotice;
    s = simulateAtomicCommit(s, plan(s, n));
    expect(s.wallet.currentBalance).toBe(40);
    expect(s.accounts.find((a) => a.id === 'test-cash')?.balance).toBe(150);
    expect(s.accounts.find((a) => a.id === 'test-card')?.balance).toBe(-200);
    expect(countsAsIncomeForCashflowKpi(s.financialTransactions[0])).toBe(false);
    expect(preflightCashbackNotice(s, n).kind).toBe('already_posted');
  });
  it('blocks insufficient wallet and wrong or foreign-currency destination; no fallback cash posting', () => {
    const s = simulateAtomicCommit(empty(), plan(empty(), earn('r1', '60.00')));
    for (const n of [redeem('r2', '60.01'), redeem('r2', '50.00', 'test-cash'),
      redeem('r2', '50.00', 'other-card'), redeem('r2', '50.00', 'usd-card')]) {
      expect(preflightCashbackNotice(s, n).kind).toBe('blocked');
    }
  });
  it('blocks the retry if the linked financial transaction is missing, pending, wrong or duplicated', () => {
    let s = simulateAtomicCommit(empty(), plan(empty(), earn('r1', '60.00')));
    const n = redeem('r2', '50.00');
    s = simulateAtomicCommit(s, plan(s, n));
    expect(preflightCashbackNotice({ ...s, links: [] }, n).kind).toBe('blocked');
    expect(preflightCashbackNotice({ ...s, financialTransactions: [] }, n).kind).toBe('blocked');
    expect(preflightCashbackNotice({ ...s, financialTransactions: [{ ...s.financialTransactions[0], status: 'Pending' }] }, n).kind).toBe('blocked');
    expect(preflightCashbackNotice({ ...s, financialTransactions: [...s.financialTransactions, ...s.financialTransactions] }, n).kind).toBe('blocked');
  });
  it('links a previously booked matching actual credit without moving the account balance again', () => {
    let s = simulateAtomicCommit(empty(), plan(empty(), earn('r1', '60.00')));
    const n = redeem('r2', '50.00');
    const f = plan(s, n).financialLeg!;
    s = { ...s, financialTransactions: [{
      id: 'already-booked', date: f.date, amount: 50, category: f.category, note: f.note, type: 'income',
      accountId: f.accountId, description: 'Bank credit', status: 'Approved',
    }], accounts: s.accounts.map((a) => a.id === f.accountId ? { ...a, balance: -150 } : a) };
    const p = plan(s, n);
    expect(p.financialLeg).toBeUndefined();
    expect(p.existingFinancialTransactionId).toBe('already-booked');
    s = simulateAtomicCommit(s, p);
    expect(s.accounts.find((a) => a.id === f.accountId)?.balance).toBe(-150);
    expect(s.financialTransactions).toHaveLength(1);
    expect(preflightCashbackNotice(s, n).kind).toBe('already_posted');
  });
  it('does not invent expiry and blocks expired outstanding lots until reconciled', () => {
    const expired = { ...earn('r1', '60.00'), expiresOn: '2026-09-04' } as CashbackNotice;
    const s = simulateAtomicCommit(empty(), plan(empty(), expired));
    expect(preflightCashbackNotice(s, redeem('r2', '50.00')).kind).toBe('blocked');
    expect(plan(empty(), earn('r3', '1.00')).openLot?.expiresOn).toBeUndefined();
  });
});
describe('verified cashback expiry display', () => {
  it('never infers a pending expiry from an old consumed or unhydrated earned event', () => {
    const wallet = { ...mockWallet, templateKey: 'card_cashback' };
    const original: RewardsTransaction = { id: 'earned', accountId: wallet.id, transactionType: 'earn', amount: 7.25,
      fiatEquivalent: 7.25, effectiveDate: '2026-09-03', expiresOn: '2026-10-01', idempotencyKey: 'fixture-earned', status: 'posted' };
    const lot: RewardsLot = { id: 'fixture-lot', accountId: wallet.id, earnTxId: original.id, quantityRemaining: 0, expiresOn: original.expiresOn };
    expect(rewardsExpiringWithinDays([wallet], [original], 30, '2026-09-10', [lot])).toEqual([]);
    expect(rewardsExpiringWithinDays([wallet], [original], 30, '2026-09-10')).toEqual([]);
    expect(rewardsExpiringWithinDays([wallet], [original], 30, '2026-09-10', [{ ...lot, quantityRemaining: 1.25 }])).toEqual([
      { accountId: wallet.id, providerName: wallet.providerName, expiresOn: '2026-10-01', amount: 1.25 },
    ]);
    expect(rewardsExpiringWithinDays([{ ...wallet, templateKey: 'qitaf' }], [original], 30, '2026-09-10')).toHaveLength(1);
  });
});
