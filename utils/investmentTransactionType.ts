import type { InvestmentTransaction } from '../types';

export const normalizeInvestmentTransactionType = (type: unknown): string =>
  String(type ?? '').trim().toLowerCase();

export const isInvestmentTransactionType = (
  type: unknown,
  expected: InvestmentTransaction['type'],
): boolean => normalizeInvestmentTransactionType(type) === expected;

/** Dividend credit and explicitly source-reviewed debit, never a fee or external flow. */
export const isDividendMovement=(type:unknown):boolean=>['dividend','dividend_reversal'].includes(normalizeInvestmentTransactionType(type));
export const isDividendReversal=(type:unknown):boolean=>normalizeInvestmentTransactionType(type)==='dividend_reversal';
