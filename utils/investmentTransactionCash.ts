import type { InvestmentTransaction } from '../types';

/**
 * Returns the effective cash amount for an investment transaction.
 * Prefers stored `total`, then legacy `amount`, then derives from quantity×price (+/- fees for buy/sell).
 */
export function getInvestmentTransactionCashAmount(tx: Partial<InvestmentTransaction> & { amount?: number; fees?: number }): number {
  const type = String(tx.type ?? '').toLowerCase();
  const total = Number((tx as any).total ?? tx.amount ?? 0);
  if (Number.isFinite(total) && total > 0) return total;

  // Withdrawals / fees / VAT / etc. are often stored as negative cash legs; use magnitude like `deltaForInvestmentTrade`.
  if (type !== 'buy' && type !== 'sell') {
    if (Number.isFinite(total) && total < 0) return Math.abs(total);
    return 0;
  }

  const qty = Number(tx.quantity ?? 0);
  const price = Number(tx.price ?? 0);
  const fees = Math.max(0, Number((tx as any).fees ?? 0));
  const basis = Number.isFinite(qty) && Number.isFinite(price) ? qty * price : 0;
  if (!(basis > 0)) return 0;

  if (type === 'buy') return basis + fees;
  if (type === 'sell') return Math.max(0, basis - fees);
  return 0;
}

/** Signed native distribution only. A reversal magnitude is never normalized to income. */
export function signedNativeDistributionAmount(tx:Partial<InvestmentTransaction>&{amount?:number}):number {const t=String(tx.type??'').toLowerCase();const amt=getInvestmentTransactionCashAmount(tx);return t==='dividend_reversal'?-amt:t==='dividend'?amt:0;}
/** Exact source SAR for reversal; undefined means missing native-to-SAR authority. */
export function sourceReversalSar(tx:Partial<InvestmentTransaction>):number|undefined {if(tx.type!=='dividend_reversal')return undefined;const value=tx.reviewedDividendReversalSettledSar;if(tx.currency==='SAR'){const v=Number(tx.total);return value!=null&&String(value).trim()!==''&&Number(value)===v&&Number.isFinite(v)&&v>0?-v:undefined;}if(tx.currency==='USD'&&value!=null&&String(value).trim()!==''&&Number.isFinite(Number(value))&&Number(value)>0)return -Number(value);return undefined;}
