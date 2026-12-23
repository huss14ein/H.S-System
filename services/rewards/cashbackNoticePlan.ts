/**
 * TEST-ONLY proposal: preflight of a confirmed cash-rewards wallet event.
 *
 * It deliberately has no database writes. The existing rewards client orchestrator
 * cannot guarantee atomic reward/cash posting. A server transaction must revalidate
 * the same plan against locked, owner-scoped rows, commit once, and return persisted
 * IDs before this planner can be used in a live entry point.
 */
import type { Account, RewardsAccount, RewardsLot, RewardsTransaction, RewardsTxLink, Transaction } from '../../types';
import { REWARDS_CASH_DEPOSIT_CATEGORY, REWARDS_STATEMENT_CREDIT_CATEGORY } from './rewardsDomain';

type NoticeBase = {
  /** Stable issuer event reference, or a verified original notification fingerprint.
   * Must survive repeated ingestion; never generated from Date.now() or chat arrival ID. */
  sourceReference: string;
  effectiveDate: string;
  amountSar: string;
  walletId: string;
};

export type CashbackNotice =
  | (NoticeBase & { kind: 'earn'; confirmedWalletCredit: true; expiresOn?: string })
  | (NoticeBase & {
    kind: 'redeem';
    confirmedPostedRedemption: true;
    destination: { kind: 'statement_credit' | 'cash_deposit'; accountId: string };
  });

type State = {
  wallet: RewardsAccount;
  transactions: RewardsTransaction[];
  lots: RewardsLot[];
  links: RewardsTxLink[];
  accounts: Account[];
  financialTransactions: Transaction[];
};

type FinancialLeg = {
  accountId: string;
  deltaHalalas: number;
  category: typeof REWARDS_STATEMENT_CREDIT_CATEGORY | typeof REWARDS_CASH_DEPOSIT_CATEGORY;
  type: 'income';
  date: string;
  note: string;
};

export type CashbackPreflight =
  | { kind: 'blocked'; reason: string }
  | { kind: 'already_posted'; rewardTransactionId: string; financialTransactionId?: string }
  | {
    kind: 'plan';
    idempotencyKey: string;
    walletBalanceBeforeHalalas: number;
    walletBalanceAfterHalalas: number;
    reward: Omit<RewardsTransaction, 'id'>;
    openLot?: { quantityHalalas: number; expiresOn?: string };
    lotDebits?: Array<{ lotId: string; beforeHalalas: number; afterHalalas: number }>;
    financialLeg?: FinancialLeg;
    /** A matching, already-posted book leg can be linked, never posted again. */
    existingFinancialTransactionId?: string;
  };

function fail(reason: string): CashbackPreflight {
  return { kind: 'blocked', reason };
}

// Parse positive verified SAR values in exact integer halalas; no silent rounding.
function amountToHalalas(raw: string): number | null {
  if (!/^(?:0|[1-9]\d*)(?:\.\d{1,2})?$/.test(raw)) return null;
  const [whole, fraction = ''] = raw.split('.');
  const value = Number(whole) * 100 + Number(fraction.padEnd(2, '0'));
  return Number.isSafeInteger(value) && value > 0 ? value : null;
}

function storedHalalas(raw: number): number | null {
  if (!Number.isFinite(raw) || raw < 0) return null;
  if (raw === 0) return 0;
  return amountToHalalas(String(raw));
}

function validYmd(value: string): boolean {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(value)) return false;
  const date = new Date(value + 'T00:00:00Z');
  return Number.isFinite(date.getTime()) && date.toISOString().slice(0, 10) === value;
}

function matchingFinancialLeg(tx: Transaction, expected: FinancialLeg): boolean {
  return tx.accountId === expected.accountId &&
    tx.date.slice(0, 10) === expected.date &&
    tx.type === expected.type && tx.category === expected.category &&
    storedHalalas(tx.amount) === expected.deltaHalalas &&
    tx.note === expected.note && (tx.status == null || tx.status === 'Approved');
}

export function preflightCashbackNotice(state: State, notice: CashbackNotice): CashbackPreflight {
  const { wallet } = state;
  if (wallet.id !== notice.walletId || wallet.archived || wallet.rewardType !== 'cash'
    || wallet.fiatCurrency !== 'SAR' || wallet.pointsPerFiatUnit !== 1) {
    return fail('Select the matching active SAR cashback wallet.');
  }
  // References are opaque privacy-safe evidence tokens, not full card/SMS contents.
  const ref = notice.sourceReference?.trim();
  if (!ref || ref.length > 200 || !/^[A-Za-z0-9_-][A-Za-z0-9_.:-]*$/.test(ref)) {
    return fail('A verified stable source reference is required; date and amount alone are not unique.');
  }
  if (!validYmd(notice.effectiveDate)) return fail('A verified original posting date is required.');
  const cents = amountToHalalas(notice.amountSar);
  if (cents == null) return fail('Enter an exact positive SAR amount with at most two decimals.');
  if (notice.kind === 'earn') {
    if (notice.confirmedWalletCredit !== true) return fail('A wallet credit must be confirmed, not an expected reward.');
    if (notice.expiresOn && (!validYmd(notice.expiresOn) || notice.expiresOn < notice.effectiveDate)) {
      return fail('Invalid verified expiry date.');
    }
  } else if (notice.confirmedPostedRedemption !== true) {
    return fail('A posted redemption and actual destination must be confirmed.');
  }

  // Do not include amount/date in the identity, otherwise conflicting details
  // from a repeat of the same source can incorrectly generate a second posting.
  const key = `cashback/v1|${wallet.id}|${notice.kind}|${ref}`;
  const conflictingKindKey = `cashback/v1|${wallet.id}|${notice.kind === 'earn' ? 'redeem' : 'earn'}|${ref}`;
  if (state.transactions.some((t) => t.idempotencyKey === conflictingKindKey)) {
    return fail('Conflicting cashback source event type.');
  }
  const note = `redemption_group:${key}`;
  let financialLeg: FinancialLeg | undefined;
  if (notice.kind === 'redeem') {
    const destination = state.accounts.find((a) => a.id === notice.destination.accountId);
    const typeMatches = notice.destination.kind === 'statement_credit'
      ? destination?.type === 'Credit'
      : destination?.type === 'Checking' || destination?.type === 'Savings';
    // Legacy accounts with no currency field require verified denomination before live posting.
    if (!destination || !typeMatches || destination.currency !== 'SAR') {
      return fail('The verified redemption destination must be a matching SAR card or cash account.');
    }
    if (wallet.linkedAccountId && notice.destination.kind === 'statement_credit'
      && destination.id !== wallet.linkedAccountId) {
      return fail('The verified destination does not match the wallet’s linked card.');
    }
    financialLeg = {
      accountId: destination.id,
      deltaHalalas: cents,
      category: notice.destination.kind === 'statement_credit'
        ? REWARDS_STATEMENT_CREDIT_CATEGORY : REWARDS_CASH_DEPOSIT_CATEGORY,
      type: 'income',
      date: notice.effectiveDate,
      note,
    };
  }

  const before = storedHalalas(wallet.currentBalance);
  if (before == null) return fail('Wallet opening balance must be reconciled first.');
  const openLots = state.lots.filter((lot) => lot.accountId === wallet.id);
  const normalized = openLots.map((lot) => ({ lot, cents: storedHalalas(lot.quantityRemaining) }));
  if (normalized.some(({ cents }) => cents == null) ||
    normalized.reduce((sum, { cents }) => sum + (cents ?? 0), 0) !== before) {
    return fail('Reward lots and wallet balance disagree; reconcile before posting.');
  }
  // This proposal is for a fully reconciled wallet with a zero opening balance
  // or explicitly audited opening adjustment. Do not accept a partial write as an
  // applied retry just because its row exists. Reversed redemptions remain in the
  // historical sum because they have a separate compensating adjustment.
  let ledgerCents = 0;
  for (const tx of state.transactions.filter((t) => t.accountId === wallet.id)) {
    const qty = storedHalalas(Math.abs(tx.amount));
    if (qty == null || tx.status === 'incomplete') return fail('Incomplete reward event history.');
    if (tx.transactionType === 'adjust') ledgerCents += tx.amount < 0 ? -qty : qty;
    else if (tx.transactionType === 'earn' || tx.transactionType === 'transfer_in') ledgerCents += qty;
    else if (tx.transactionType === 'redeem' || tx.transactionType === 'expire' || tx.transactionType === 'transfer_out') ledgerCents -= qty;
    else return fail('Unsupported reward event history.');
  }
  if (!Number.isSafeInteger(ledgerCents) || ledgerCents !== before) {
    return fail('Posted reward history and wallet balance disagree; reconcile before posting.');
  }

  const prior = state.transactions.filter((t) => t.idempotencyKey === key);
  if (prior.length > 1) return fail('Duplicate wallet event records require reconciliation.');
  if (prior.length === 1) {
    const tx = prior[0];
    if (tx.status !== 'posted' || tx.accountId !== wallet.id ||
      tx.transactionType !== notice.kind || storedHalalas(tx.amount) !== cents ||
      tx.effectiveDate !== notice.effectiveDate ||
      (notice.kind === 'earn' && (tx.expiresOn ?? null) !== (notice.expiresOn ?? null))) {
      return fail('Existing source reference has conflicting or incomplete data; reconcile, do not repost.');
    }
    const links = state.links.filter((link) => link.rewardTxId === tx.id);
    if (notice.kind === 'earn') {
      // Earn never has cash/investment legs. Its lot can be partially/fully consumed later.
      if (links.some((link) => link.financialTxId || link.investmentTxId)
        || !state.lots.some((lot) => lot.earnTxId === tx.id && lot.accountId === wallet.id)) {
        return fail('Existing earn is missing its reward-only audit trail.');
      }
      return { kind: 'already_posted', rewardTransactionId: tx.id };
    }
    if (links.length !== 1 || !links[0].financialTxId || links[0].investmentTxId
      || links[0].linkKind !== notice.destination.kind) {
      return fail('Existing redemption requires reconciliation; do not create a second leg.');
    }
    const matches = state.financialTransactions.filter((t) => t.id === links[0].financialTxId);
    if (!financialLeg || matches.length !== 1 || !matchingFinancialLeg(matches[0], financialLeg)) {
      return fail('Existing redemption destination or posted ledger leg is not verified.');
    }
    return { kind: 'already_posted', rewardTransactionId: tx.id, financialTransactionId: matches[0].id };
  }

  const after = notice.kind === 'earn' ? before + cents : before - cents;
  if (!Number.isSafeInteger(after) || after < 0) return fail('Insufficient or invalid wallet balance.');

  const plan: Extract<CashbackPreflight, { kind: 'plan' }> = {
    kind: 'plan',
    idempotencyKey: key,
    walletBalanceBeforeHalalas: before,
    walletBalanceAfterHalalas: after,
    reward: {
      accountId: wallet.id,
      transactionType: notice.kind,
      amount: cents / 100,
      fiatEquivalent: cents / 100,
      rateSnapshot: 1,
      effectiveDate: notice.effectiveDate,
      expiresOn: notice.kind === 'earn' ? notice.expiresOn ?? null : null,
      idempotencyKey: key,
      redemptionGroupId: notice.kind === 'redeem' ? key : null,
      status: 'posted',
      reason: notice.kind === 'earn' ? 'Verified cashback wallet credit' : 'Verified cashback redemption',
    },
  };
  if (notice.kind === 'earn') {
    plan.openLot = { quantityHalalas: cents, expiresOn: notice.expiresOn };
    return plan;
  }
  // Consume FEFO then oldest lot. Past-due quantity must be reconciled first,
  // not silently redeemed or expired from ambiguous evidence.
  if (normalized.some(({ lot, cents }) => !!cents && lot.expiresOn && lot.expiresOn < notice.effectiveDate)) {
    return fail('Past-due rewards require reconciliation before redemption.');
  }
  const sorted = normalized.sort((a, b) =>
    (a.lot.expiresOn ?? '9999-12-31').localeCompare(b.lot.expiresOn ?? '9999-12-31') ||
    (a.lot.createdAt ?? '').localeCompare(b.lot.createdAt ?? '') || a.lot.id.localeCompare(b.lot.id));
  let remaining = cents;
  plan.lotDebits = [];
  for (const { lot, cents: quantity } of sorted) {
    if (remaining === 0) break;
    const take = Math.min(remaining, quantity!);
    if (take > 0) plan.lotDebits.push({ lotId: lot.id, beforeHalalas: quantity!, afterHalalas: quantity! - take });
    remaining -= take;
  }
  if (remaining !== 0 || !financialLeg) return fail('Incomplete redemption plan.');

  const existing = state.financialTransactions.filter((tx) => tx.note === note);
  if (existing.length > 1 || (existing.length === 1 && !matchingFinancialLeg(existing[0], financialLeg))) {
    return fail('A conflicting financial ledger leg requires reconciliation.');
  }
  if (existing.length === 1) plan.existingFinancialTransactionId = existing[0].id;
  else plan.financialLeg = financialLeg;
  return plan;
}
