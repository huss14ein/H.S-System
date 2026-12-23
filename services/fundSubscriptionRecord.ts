import type { InvestmentTransaction } from '../types';
import { roundMoney } from '../utils/money';

/** Only explicit, statement-confirmed fund subscriptions use this path; it is not an order submission. */
export function isFundSubscriptionRecordKey(key: unknown): key is string {
  return typeof key === 'string' && key.startsWith('fund-subscription|');
}
export function fundSubscriptionRecordKey(accountId: string, portfolioId: string, orderRef: string): string {
  return 'fund-subscription|' + [accountId, portfolioId, orderRef.trim().toUpperCase()].map(encodeURIComponent).join('|');
}
// Convert a bounded decimal to an exact scaled integer. Reject precision that
// the position book or settled currency cannot represent, instead of rounding.
function scaledDecimal(n: number, scale: number): bigint | null {
  if (!Number.isFinite(n) || n < 0 || n >= 1e12) return null;
  const fixed = n.toFixed(scale);
  if (Number(fixed) !== n) return null;
  return BigInt(fixed.replace('.', ''));
}
export function validateFundSubscriptionRecord(args: {
  accountId: string; portfolioId: string; symbol: string; date: string; orderRef: string;
  quantity: number; price: number; amount: number; fees: number;
  transactions: InvestmentTransaction[];
}): string | null {
  if (!args.accountId || !args.portfolioId || !args.symbol.trim()) return 'Select the fund and portfolio.';
  if (!/^[A-Za-z0-9._/-]{1,80}$/.test(args.orderRef.trim())) return 'Enter the subscription order reference exactly as shown on the statement.';
  if (!/^\d{4}-\d{2}-\d{2}$/.test(args.date)) return 'Enter the actual subscription date.';
  const d = new Date(args.date + 'T00:00:00Z');
  if (!Number.isFinite(d.getTime()) || d.toISOString().slice(0, 10) !== args.date) return 'Enter a valid subscription date.';
  if (![args.quantity, args.price, args.amount].every(x => Number.isFinite(x) && x > 0) || !Number.isFinite(args.fees) || args.fees < 0) return 'Enter positive units, NAV and statement amount, and nonnegative fees.';
  const units = scaledDecimal(args.quantity, 8);
  const nav = scaledDecimal(args.price, 4);
  const settled = scaledDecimal(args.amount, 2);
  const fees = scaledDecimal(args.fees, 2);
  if (units === null || nav === null || settled === null || fees === null) return 'Use supported exact precision: units up to 8 decimals, NAV up to 4, and settled amounts/fees up to 2.';
  const grossHalala = (units * nav + 5000000000n) / 10000000000n;
  if (grossHalala + fees !== settled) return 'Statement amount does not match units × NAV plus fees to the halala. Check the statement.';
  const key = fundSubscriptionRecordKey(args.accountId, args.portfolioId, args.orderRef);
  const duplicate = args.transactions.some(t => t.idempotencyKey === key ||
    (t.type === 'buy' && t.portfolioId === args.portfolioId && t.symbol.trim().toUpperCase() === args.symbol.trim().toUpperCase() &&
      t.date?.slice(0, 10) === args.date && Math.abs(t.quantity - args.quantity) < 1e-8 &&
      Math.abs(t.price - args.price) < 1e-8 && roundMoney(t.total) === roundMoney(args.amount)));
  if (duplicate) return 'A matching subscription is already recorded. Review the existing transaction before recording again.';
  return null;
}
