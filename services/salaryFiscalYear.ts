import { addMonthsToKey, clampMonthStartDay, financialMonthKeyFromTransactionDate, financialMonthRangeFromKey, type FinancialMonthKey } from '../utils/financialMonth';

/** The fiscal year is named for the calendar year in which its final cycle ends.
 * Keep persisted monthly start keys intact: FY2027, month 1, is key 2026/12
 * for a 28th-start salary cycle. Calendar reports remain independently explicit. */
export function salaryFiscalYearOfDate(date: string | Date, monthStartDay: unknown): number {
  const startKey = financialMonthKeyFromTransactionDate(date, monthStartDay);
  if(!Number.isFinite(startKey.year)||!Number.isFinite(startKey.month))throw Error('Invalid financial date');
  return startKey.year + (clampMonthStartDay(monthStartDay, 1) > 1 && startKey.month === 12 ? 1 : 0);
}

export function salaryFiscalYearKeys(year: number, monthStartDay: unknown): FinancialMonthKey[] {
  if (!Number.isInteger(year) || year < 1900 || year > 9998) throw new Error('Invalid fiscal year');
  const startKey = clampMonthStartDay(monthStartDay, 1) > 1
    ? { year: year - 1, month: 12 } : { year, month: 1 };
  return Array.from({ length: 12 }, (_, i) => addMonthsToKey(startKey, i));
}

export function salaryFiscalYearRange(year: number, monthStartDay: unknown): { start: Date; end: Date; keys: FinancialMonthKey[] } {
  const keys = salaryFiscalYearKeys(year, monthStartDay);
  return { start: financialMonthRangeFromKey(keys[0], monthStartDay).start, end: financialMonthRangeFromKey(keys[11], monthStartDay).end, keys };
}

/** As-of cutoffs never imply future period completeness. */
export function salaryFiscalYearToDate(now: Date, monthStartDay: unknown) {
  const year = salaryFiscalYearOfDate(now, monthStartDay);
  const {start,end,keys} = salaryFiscalYearRange(year, monthStartDay);
  const current = financialMonthKeyFromTransactionDate(now, monthStartDay);
  const index = keys.findIndex(k => k.year === current.year && k.month === current.month);
  if(index < 0) throw new Error('Current financial cycle is outside the fiscal year');
  return {year,start,end: now < end ? now : end, keys: keys.slice(0,index+1)};
}
