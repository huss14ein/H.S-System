import type { Account, Transaction } from '../../types';
import { isHistoricalTransferRestorationRow } from './historicalTransferRestoration';
import { roundMoney } from '../../utils/money';
import {
  OPENING_BALANCE_CATEGORY,
  RECONCILIATION_ADJUSTMENT_CATEGORY,
  type ReconciliationMechanism,
} from './constants';
import { appCalendarTodayYmd } from './constants';

/** Stable note prefix for broker-cash reconcile rows (investment ledger). */
export const INVESTMENT_RECONCILIATION_NOTE_PREFIX = 'reconciliation:reconcile_balance:' as const;

/**
 * Broker-cash Reconcile Balance posts as deposit/withdrawal so Σ(ledger) can move with balance,
 * but those rows are **not** economic capital in/out (ROI / Invested / Withdrawn). Period MTM may
 * still include them so cash-balance corrections do not look like performance.
 */
export function isInvestmentReconciliationCashAdjustment(tx: {
  type?: string | null;
  note?: string | null;
  description?: string | null;
  category?: string | null;
  idempotencyKey?: string | null;
}): boolean {
  const typ = String(tx.type ?? '').trim().toLowerCase();
  if (typ !== 'deposit' && typ !== 'withdrawal') return false;
  const note = String(tx.note ?? '').trim();
  const desc = String(tx.description ?? '').trim();
  const category = String(tx.category ?? '').trim();
  if (note.toLowerCase().startsWith('reconciliation:')) return true;
  if (/^reconciliation adjustment\s*:/i.test(note)) return true;
  if (/reconciliation adjustment/i.test(desc)) return true;
  if (category.toLowerCase() === RECONCILIATION_ADJUSTMENT_CATEGORY.toLowerCase()) return true;
  // Idempotency keys stamped onto investment rows by the reconcile engine.
  const idem = String(tx.idempotencyKey ?? '').trim().toLowerCase();
  if (idem.includes('|reconcile_balance|') || idem.includes('|opening_balance|')) return true;
  return false;
}

/**
 * A corporate cash-in-lieu or reverse-split residual is never new external
 * capital. The internal key is a classification HOLD, not proof that the
 * receipt actually occurred. Exact source custody determines receipt/basis/FX.
 * Preserve the raw cash movement for reconciliation, but never count it as external funding
 * from it or allow legacy editing to turn it into an ordinary deposit.
 */
export function isCorporateCashDispositionCandidate(tx: {
  type?: string | null;
  idempotencyKey?: string | null;
  idempotency_key?: string | null;
}): boolean {
  const typ = String(tx.type ?? '').trim().toLowerCase();
  if (typ !== 'deposit' && typ !== 'withdrawal') return false;
  return [tx.idempotencyKey, tx.idempotency_key].some(key =>
    /^(cash-in-lieu|reverse-split-fraction)\|/i.test(String(key ?? '').trim())
  );
}

/** Both legs are locked together; the genuine dividend remains income, never capital. */
export function isHistoricalDividendRestorationRow(tx: {
  historicalDividendRestorationId?: string | null;
  historical_dividend_restoration_id?: string | null;
  note?: string | null;
}): boolean {
  const note = String(tx.note ?? '');
  return Boolean(tx.historicalDividendRestorationId ?? tx.historical_dividend_restoration_id)
    || note.startsWith('historical_statement: verified dividend;')
    || note.startsWith('historical_statement: verified dividend date;')
    || note.startsWith('reconciliation:historical_basis:');
}

export function isLockedHistoricalInvestmentRow(tx: Parameters<typeof isInvestmentReconciliationCashAdjustment>[0]
  & Parameters<typeof isHistoricalDividendRestorationRow>[0] & Parameters<typeof isHistoricalTransferRestorationRow>[0]): boolean {
  return isCorporateCashDispositionCandidate(tx) || isInvestmentReconciliationCashAdjustment(tx) || isHistoricalDividendRestorationRow(tx) || isHistoricalTransferRestorationRow(tx) || String(tx.note??'').startsWith('historical_statement: verified trade history');
}

/** Cash bucket replay can skip a complete exact offset pair to prevent order-dependent FX allocation.
 * A partial time slice must retain the historical dividend so as-of history is not suppressed. */
export function excludeBalancedHistoricalDividendPairs(txs: readonly import('../../types').InvestmentTransaction[]) {
  const groups = new Map<string, import('../../types').InvestmentTransaction[]>();
  for (const t of txs) {
    const key = t.historicalDividendRestorationId ?? (t as { historical_dividend_restoration_id?: string }).historical_dividend_restoration_id;
    if (!key) continue;
    const list = groups.get(key) ?? [];
    list.push(t);
    groups.set(key, list);
  }
  const skip = new Set<string>();
  for (const rows of groups.values()) {
    if (rows.length !== 2) continue;
    const dividend = rows.find(t => t.type === 'dividend');
    const basis = rows.find(t => t.type === 'withdrawal' && t.note?.startsWith('reconciliation:historical_basis:'));
    if (!dividend || !basis || dividend.accountId !== basis.accountId || dividend.portfolioId !== basis.portfolioId
      || dividend.currency !== basis.currency || !['USD','SAR'].includes(String(dividend.currency))
      || Number(dividend.total) <= 0 || Number(dividend.total) !== Number(basis.total)
      || String(dividend.date).slice(0,10)>String(basis.date).slice(0,10)) continue;
    skip.add(dividend.id); skip.add(basis.id);
  }
  return txs.filter(t => !skip.has(t.id));
}

/** Economic capital deposit — excludes broker-cash reconcile↑ rows. */
export function isCapitalInvestmentDeposit(tx: {
  type?: string | null;
  note?: string | null;
  description?: string | null;
  category?: string | null;
  idempotencyKey?: string | null;
  idempotency_key?: string | null;
}): boolean {
  return String(tx.type ?? '').trim().toLowerCase() === 'deposit' && !isCorporateCashDispositionCandidate(tx) && !isInvestmentReconciliationCashAdjustment(tx);
}

/** Economic capital withdrawal — excludes broker-cash reconcile↓ rows. */
export function isCapitalInvestmentWithdrawal(tx: {
  type?: string | null;
  note?: string | null;
  description?: string | null;
  category?: string | null;
  idempotencyKey?: string | null;
  idempotency_key?: string | null;
}): boolean {
  return String(tx.type ?? '').trim().toLowerCase() === 'withdrawal' && !isCorporateCashDispositionCandidate(tx) && !isInvestmentReconciliationCashAdjustment(tx);
}

/**
 * Trade-log label for investment ledger rows. Broker-cash reconcile uses deposit/withdrawal
 * types for cash identity only — never show those as economic WITHDRAWAL/DEPOSIT in the UI.
 */
export function investmentLedgerTypeLabel(tx: {
  type?: string | null;
  note?: string | null;
  description?: string | null;
  category?: string | null;
  idempotencyKey?: string | null;
  idempotency_key?: string | null;
}): string {
  if (isCorporateCashDispositionCandidate(tx)) return 'CORPORATE CASH – REVIEW';
  const typ = String(tx.type ?? '').trim().toLowerCase();
  if (/^reconciliation:historical_(?:(?:transfer|trade)_)?basis:/.test(String(tx.note ?? ''))) return 'HISTORY BASIS';
  if (isInvestmentReconciliationCashAdjustment(tx)) {
    if (typ === 'withdrawal') return 'RECONCILE↓';
    if (typ === 'deposit') return 'RECONCILE↑';
    return 'RECONCILE';
  }
  return typ.toUpperCase() || '—';
}

export function isInvestmentLedgerTypeCapitalOutflow(tx: {
  type?: string | null;
  note?: string | null;
  description?: string | null;
  category?: string | null;
  idempotencyKey?: string | null;
  idempotency_key?: string | null;
}): boolean {
  if (isCorporateCashDispositionCandidate(tx)) return false;
  const typ = String(tx.type ?? '').trim().toLowerCase();
  if (typ !== 'sell' && typ !== 'withdrawal') return false;
  if (typ === 'withdrawal' && isInvestmentReconciliationCashAdjustment(tx)) return false;
  return true;
}

export function isInvestmentLedgerTypeCapitalInflow(tx: {
  type?: string | null;
  note?: string | null;
  description?: string | null;
  category?: string | null;
  idempotencyKey?: string | null;
  idempotency_key?: string | null;
}): boolean {
  if (isCorporateCashDispositionCandidate(tx)) return false;
  const typ = String(tx.type ?? '').trim().toLowerCase();
  if (typ !== 'buy' && typ !== 'deposit') return false;
  if (typ === 'deposit' && isInvestmentReconciliationCashAdjustment(tx)) return false;
  return true;
}

/** Signed ledger amount: income positive, expense negative (matches account Σ(tx.amount)). */
export function buildCashReconcileLedgerTransaction(args: {
  account: Account;
  delta: number;
  mechanism: 'reconcile_balance' | 'opening_balance';
  effectiveDate?: string;
  reason: string;
}): Omit<Transaction, 'id' | 'user_id'> {
  const delta = roundMoney(Number(args.delta) || 0);
  const category =
    args.mechanism === 'opening_balance' ? OPENING_BALANCE_CATEGORY : RECONCILIATION_ADJUSTMENT_CATEGORY;
  return {
    date: (args.effectiveDate || appCalendarTodayYmd()).slice(0, 10),
    description: `${category}: ${args.reason}`.slice(0, 200),
    amount: delta,
    category,
    accountId: args.account.id,
    type: delta >= 0 ? 'income' : 'expense',
    note: `reconciliation:${args.mechanism}`,
  };
}

export function buildBrokerCashReconcileInvestmentRow(args: {
  accountId: string;
  portfolioId?: string | null;
  delta: number;
  currency: 'SAR' | 'USD';
  effectiveDate?: string;
  reason: string;
  idempotencyKey?: string | null;
}): {
  type: 'deposit' | 'withdrawal';
  total: number;
  date: string;
  accountId: string;
  portfolioId?: string;
  currency: 'SAR' | 'USD';
  note: string;
  symbol?: string;
  idempotencyKey?: string;
} {
  const abs = Math.abs(roundMoney(Number(args.delta) || 0));
  const isDeposit = (Number(args.delta) || 0) >= 0;
  const reason = String(args.reason ?? '').trim() || 'Broker cash reconcile';
  const idem = args.idempotencyKey != null && String(args.idempotencyKey).trim() !== ''
    ? String(args.idempotencyKey).trim()
    : undefined;
  return {
    type: isDeposit ? 'deposit' : 'withdrawal',
    total: abs,
    date: (args.effectiveDate || appCalendarTodayYmd()).slice(0, 10),
    accountId: args.accountId,
    portfolioId: args.portfolioId || undefined,
    currency: args.currency,
    /** Detected by {@link isInvestmentReconciliationCashAdjustment} — excluded from capital withdrawals/deposits. */
    note: `${INVESTMENT_RECONCILIATION_NOTE_PREFIX} ${reason}`.slice(0, 200),
    symbol: undefined,
    ...(idem ? { idempotencyKey: idem } : {}),
  };
}

export function pendingApprovalsBlockAccount(
  accountId: string,
  transactions: Transaction[] | undefined,
): boolean {
  return (transactions ?? []).some((t) => {
    if (String(t.accountId) !== String(accountId)) return false;
    const status = String(t.status ?? '').toLowerCase();
    return status === 'pending' || status === 'pending_approval' || status === 'awaiting_approval';
  });
}

export function isCashReconcileEligibleAccount(account: Pick<Account, 'type'>): boolean {
  const t = String(account.type ?? '');
  return t === 'Checking' || t === 'Savings' || t === 'Credit' || t === 'Investment';
}

export function mechanismForEntity(
  entityType: string,
  fallback: ReconciliationMechanism = 'reconcile_balance',
): ReconciliationMechanism {
  switch (entityType) {
    case 'asset':
      return 'asset_revaluation';
    case 'commodity':
      return 'commodity_revaluation';
    case 'liability':
      return 'liability_restatement';
    case 'holding':
      return 'reconcile_quantity';
    case 'sukuk_position':
      return 'sukuk_face_yield';
    default:
      return fallback;
  }
}
