import { evaluateHistoricalCashBridge, type CashBridgeSide } from './historicalCashBridge';

/** A statement pair may restore missing history, but never silently move today's cash. */
export type TransferLeg = Readonly<{
  accountId: string; postedDate: string; statementReference: string;
  signedAmountMinor: number; currency: 'SAR' | 'USD';
  storedMatchCount: number; statementMatchCount: number;
  statement: CashBridgeSide; ledger: CashBridgeSide;
  statementComplete: boolean; ledgerComplete: boolean;
}>;
export type HistoricalTransferPlan =
  | { ok: true; kind: 'history_only'; principalMinor: number; cashDeltaMinor: 0; legs: readonly TransferLeg[] }
  | { ok: false; reason: string };

export function previewHistoricalTransfer(input: {
  debit: TransferLeg; credit: TransferLeg; cutoff: string; currentCutoff: string;
  independentlyVerifiedPair: boolean; closedPeriods: readonly string[];
}): HistoricalTransferPlan {
  const { debit, credit, cutoff, currentCutoff } = input;
  const reject = (reason: string): HistoricalTransferPlan => ({ ok: false, reason });
  if (!input.independentlyVerifiedPair) return reject('Both statement references must corroborate the same transfer.');
  if (!debit.accountId || !credit.accountId || debit.accountId === credit.accountId || debit.currency !== credit.currency) return reject('Distinct accounts and identical currency required.');
  if (!Number.isSafeInteger(debit.signedAmountMinor) || debit.signedAmountMinor >= 0 || credit.signedAmountMinor !== -debit.signedAmountMinor) return reject('Principal legs must be equal and opposite.');
  const legs = [debit, credit] as const;
  for (const leg of legs) {
    if (!leg.statementReference.trim() || leg.statementMatchCount !== 1) return reject('Ambiguous external reference.');
    if (leg.storedMatchCount !== 0) return reject('A matching or possible existing leg must be investigated before posting.');
    if (!/^\d{4}-\d{2}-\d{2}$/.test(leg.postedDate) || !Number.isFinite(Date.parse(leg.postedDate)) || new Date(leg.postedDate).toISOString().slice(0, 10) !== leg.postedDate || leg.postedDate > cutoff) return reject('Invalid posting date or not historical at the verified cutoff.');
    if (input.closedPeriods.includes(leg.postedDate.slice(0, 7))) return reject('A posting period is locked.');
    const bridge = evaluateHistoricalCashBridge({ cutoff, currentCutoff, statement: leg.statement, ledger: leg.ledger, statementComplete: leg.statementComplete, ledgerComplete: leg.ledgerComplete });
    if (!bridge.ok) return reject(bridge.reason);
    if (bridge.currentGapMinor !== 0) return reject('Current independently evidenced balance is not matched; this is not a history-only correction.');
  }
  return { ok: true, kind: 'history_only', principalMinor: credit.signedAmountMinor, cashDeltaMinor: 0, legs };
}
