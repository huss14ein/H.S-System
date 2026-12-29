import {signedNativeDistributionAmount} from '../utils/investmentTransactionCash';
import {isDividendMovement} from '../utils/investmentTransactionType';
/**
 * Reconciliation logic (spec §25).
 * Holdings vs buy/sell ledger; dividends vs cash; liability vs payments; exception report.
 */

import type { CorporateActionEvent, Holding, InvestmentPortfolio, InvestmentTransaction, Liability, Transaction } from '../types';
import { isInvestmentTransactionType } from '../utils/investmentTransactionType';
import { applyCorporateAction } from './corporateActions';
import {
  corporateActionFromEvent,
  corporateActionEventToRow,
  resolveManualPortfolioInitialHoldings,
} from './corporateActionApply';
import { filterTransactionsForPortfolioReplay } from './portfolioTransactionScope';

/** Compare sum of (buy - sell) quantity to current holding quantity. */
export function reconcileHoldings(args: {
  holding: Pick<Holding, 'id' | 'symbol' | 'quantity'>;
  trades: Pick<InvestmentTransaction, 'symbol' | 'type' | 'quantity'>[];
}): { ledgerQuantity: number; storedQuantity: number; drift: number; ok: boolean } {
  const symbol = String(args.holding.symbol ?? '').toUpperCase();
  const stored = Math.max(0, Number(args.holding.quantity) || 0);
  let ledger = 0;
  (args.trades ?? []).forEach((t) => {
    if (String(t.symbol).toUpperCase() !== symbol) return;
    if (isInvestmentTransactionType(t.type, 'buy')) ledger += Math.max(0, Number(t.quantity) || 0);
    if (isInvestmentTransactionType(t.type, 'sell')) ledger -= Math.max(0, Number(t.quantity) || 0);
  });
  const drift = stored - ledger;
  const ok = Math.abs(drift) < 0.0001;
  return { ledgerQuantity: ledger, storedQuantity: stored, drift, ok };
}

/** Replay-aware holdings reconcile — accounts for stock splits and other corporate actions. */
export function reconcileHoldingsWithCorporateActionsSync(args: {
  portfolio: InvestmentPortfolio;
  symbol: string;
  transactions: InvestmentTransaction[];
  corporateActionEvents: CorporateActionEvent[];
}): { ledgerQuantity: number; storedQuantity: number; drift: number; ok: boolean } {
  const sym = String(args.symbol ?? '').toUpperCase();
  const holding = args.portfolio.holdings?.find((h) => String(h.symbol ?? '').toUpperCase() === sym);
  const stored = Math.max(0, Number(holding?.quantity) || 0);
  const portfolioTxs = filterTransactionsForPortfolioReplay({
    portfolioId: args.portfolio.id,
    transactions: args.transactions,
    holdingSymbols: [sym, ...(args.portfolio.holdings ?? []).map((h) => String(h.symbol ?? ''))],
    accountId: args.portfolio.accountId ?? (args.portfolio as { account_id?: string }).account_id,
  }).filter((t) => String(t.symbol ?? '').toUpperCase() === sym);
  const hasSymbolBuys = portfolioTxs.some((t) => isInvestmentTransactionType(t.type, 'buy'));
  const events = args.corporateActionEvents
    .filter(
      (e) =>
        e.portfolioId === args.portfolio.id &&
        e.status !== 'reversed' &&
        String(e.symbol ?? '').toUpperCase() === sym,
    )
    .sort((a, b) => String(a.executionDate).localeCompare(String(b.executionDate)));
  const rows = events.map(corporateActionEventToRow);

  let holdingLike: { quantity: number; avgCost: number };
  if (hasSymbolBuys) {
    let ledgerQty = 0;
    portfolioTxs.forEach((t) => {
      if (isInvestmentTransactionType(t.type, 'buy')) ledgerQty += Math.max(0, Number(t.quantity) || 0);
      if (isInvestmentTransactionType(t.type, 'sell')) ledgerQty -= Math.max(0, Number(t.quantity) || 0);
    });
    holdingLike = { quantity: Math.max(0, ledgerQty), avgCost: Number(holding?.avgCost) || 0 };
  } else if (events.length > 0) {
    const seed = resolveManualPortfolioInitialHoldings(args.portfolio, rows, 'replay_derived').find(
      (h) => h.symbol === sym,
    );
    holdingLike = seed ?? { quantity: stored, avgCost: Number(holding?.avgCost) || 0 };
  } else {
    // Sell-only / manual: holdings qty is source of truth (sells applied in recordTrade, not re-summed here).
    holdingLike = { quantity: stored, avgCost: Number(holding?.avgCost) || 0 };
  }

  for (const ev of events) {
    const applied = applyCorporateAction({
      action: corporateActionFromEvent(ev),
      holding: holdingLike,
    });
    holdingLike = { quantity: applied.quantity, avgCost: applied.avgCost };
  }
  const expected = holdingLike.quantity;
  const drift = stored - expected;
  return {
    ledgerQuantity: expected,
    storedQuantity: stored,
    drift,
    ok: Math.abs(drift) < 0.0001,
  };
}

/** Sum dividend transactions for an account vs expected (from holdings); simplified. */
export function reconcileDividends(args: {
  accountId: string;
  dividendTxs: Pick<InvestmentTransaction, 'accountId' | 'type' | 'total'>[];
  /** Expected total from holdings (optional). */
  expectedFromHoldings?: number;
}): { recordedTotal: number; expectedTotal: number; drift: number } {
  const recorded = (args.dividendTxs ?? [])
    .filter((t) => t.accountId === args.accountId && isDividendMovement(t.type))
    .reduce((s,t)=>s+signedNativeDistributionAmount(t as InvestmentTransaction),0);
  const expected = Number(args.expectedFromHoldings) ?? 0;
  return { recordedTotal: recorded, expectedTotal: expected, drift: expected - recorded };
}

/** Liability balance vs sum of payments (transactions tagged to this liability). */
export function reconcileLiabilities(args: {
  liability: Pick<Liability, 'id' | 'amount'>;
  /** Payments: expenses or transfers linked to this liability (e.g. by category or note). */
  paymentTxs: Pick<Transaction, 'amount' | 'category' | 'note'>[];
  /** Optional: opening balance to start from. */
  openingBalance?: number;
}): { storedBalance: number; paymentNet: number; drift: number } {
  const stored = Math.abs(Number(args.liability.amount) ?? 0);
  const paymentNet = (args.paymentTxs ?? []).reduce((s, t) => s + (Number(t.amount) ?? 0), 0);
  const opening = Number(args.openingBalance) ?? 0;
  const expected = opening - paymentNet;
  const drift = stored - expected;
  return { storedBalance: stored, paymentNet, drift };
}

export interface ReconciliationException {
  type: 'cash' | 'holding' | 'dividend' | 'liability';
  id: string;
  message: string;
  severity: 'warning' | 'error';
}

/** Aggregate exceptions from cash, holdings, dividends, liabilities. */
export function reconciliationExceptionReport(args: {
  cashExceptions: {
    accountId: string;
    drift: number;
    showWarning: boolean;
    /** Checking/Savings book currency for the drift amount. */
    bookCurrency?: string;
    /** Display name for the account. */
    accountLabel?: string;
  }[];
  holdingExceptions: { symbol: string; drift: number }[];
  dividendExceptions?: { accountId: string; drift: number }[];
  liabilityExceptions?: { liabilityId: string; drift: number }[];
}): ReconciliationException[] {
  const out: ReconciliationException[] = [];
  (args.cashExceptions ?? []).forEach((c) => {
    if (!c.showWarning) return;
    const cur = c.bookCurrency ?? 'book ccy';
    const lab = c.accountLabel ? `${c.accountLabel} (${c.accountId})` : c.accountId;
    out.push({
      type: 'cash',
      id: c.accountId,
      message: `Cash balance drift: ${c.drift.toFixed(2)} ${cur} — ${lab}`,
      severity: Math.abs(c.drift) > 500 ? 'error' : 'warning',
    });
  });
  (args.holdingExceptions ?? []).forEach((h) => {
    if (Math.abs(h.drift) < 0.0001) return;
    out.push({
      type: 'holding',
      id: h.symbol,
      message: `Holding quantity drift: ${h.drift.toFixed(4)}`,
      severity: 'warning',
    });
  });
  (args.dividendExceptions ?? []).forEach((d) => {
    if (Math.abs(d.drift) < 0.01) return;
    out.push({
      type: 'dividend',
      id: d.accountId,
      message: `Dividend ledger drift: ${d.drift.toFixed(2)}`,
      severity: 'warning',
    });
  });
  (args.liabilityExceptions ?? []).forEach((l) => {
    if (Math.abs(l.drift) < 0.01) return;
    out.push({
      type: 'liability',
      id: l.liabilityId,
      message: `Liability balance drift: ${l.drift.toFixed(2)}`,
      severity: Math.abs(l.drift) > 500 ? 'error' : 'warning',
    });
  });
  return out;
}
