import { roundMoney } from '../../utils/money';
import { exactBookedCashAmount, exactBookedCashDelta } from '../../utils/exactBookedCash';
import type { ReconciliationAdjustment } from './types';
import { appCalendarTodayYmd } from './constants';
import { buildCashReconcileLedgerTransaction, buildBrokerCashReconcileInvestmentRow } from './cashDelta';
import type { Account } from '../../types';

export function assertCanReverseAdjustment(adj: ReconciliationAdjustment | null | undefined): string | null {
  if (!adj) return 'Adjustment not found.';
  if (adj.status === 'reversed') {
    return 'This adjustment was already reversed. Apply a new forward adjustment instead.';
  }
  if (adj.status === 'noop') return 'No-op adjustments cannot be reversed.';
  if (adj.reversedByAdjustmentId) {
    return 'This adjustment was already reversed. Apply a new forward adjustment instead.';
  }
  if (adj.entityType === 'account' && (exactBookedCashAmount(adj.delta) === null ||
      exactBookedCashDelta(adj.beforeValue, adj.actualValue) !== adj.delta)) {
    return 'Archived cash adjustment does not reconcile exactly in booked minor units; review source evidence before reversing.';
  }
  return null;
}

/** Inverse actual/before for reverse preview. */
export function reverseTargets(adj: ReconciliationAdjustment): {
  beforeValue: number;
  actualValue: number;
  delta: number;
} {
  if (adj.entityType === 'account') {
    const exactDelta = exactBookedCashDelta(adj.actualValue, adj.beforeValue);
    if (exactDelta === null || exactBookedCashAmount(adj.delta) === null || exactDelta !== -adj.delta) {
      throw new Error('Archived cash adjustment does not reconcile exactly; review source evidence before reversing.');
    }
    return { beforeValue: adj.actualValue, actualValue: adj.beforeValue, delta: exactDelta };
  }
  return {
    beforeValue: adj.actualValue,
    actualValue: adj.beforeValue,
    delta: roundMoney(-Number(adj.delta) || 0),
  };
}

export function buildReverseCashLedgerTx(args: {
  account: Account;
  original: ReconciliationAdjustment;
  reason: string;
}) {
  const { delta } = reverseTargets(args.original);
  return buildCashReconcileLedgerTransaction({
    account: args.account,
    delta,
    mechanism: 'reconcile_balance',
    effectiveDate: appCalendarTodayYmd(),
    reason: args.reason,
  });
}

export function buildReverseBrokerCashRow(args: {
  accountId: string;
  portfolioId?: string | null;
  original: ReconciliationAdjustment;
  reason: string;
}) {
  const { delta } = reverseTargets(args.original);
  return buildBrokerCashReconcileInvestmentRow({
    accountId: args.accountId,
    portfolioId: args.portfolioId,
    delta,
    currency: args.original.currency,
    effectiveDate: appCalendarTodayYmd(),
    reason: args.reason,
  });
}
