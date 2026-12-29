import { describe, expect, it } from 'vitest';
import {
  countsAsExpenseForCashflowKpi,
  countsAsIncomeForCashflowKpi,
  isInternalTransferTransaction,
  isExcludedFromCashflowKpis,
  isSourceMovementClassificationHeld,
  SOURCE_MOVEMENT_CLASSIFICATION_HELD,
} from '../services/transactionFilters';

describe('transactionFilters', () => {
  it('flags transfer category as internal transfer', () => {
    expect(isInternalTransferTransaction({ category: 'Transfer' })).toBe(true);
    expect(isInternalTransferTransaction({ category: 'Transfers' })).toBe(true);
    expect(isInternalTransferTransaction({ category: ' transfer ' })).toBe(true);
    expect(isInternalTransferTransaction({ category: 'Transfers ' })).toBe(true);
    expect(isInternalTransferTransaction({ category: 'Food' })).toBe(false);
  });

  it('excludes transfer expenses/income from cashflow KPIs', () => {
    expect(countsAsExpenseForCashflowKpi({ type: 'expense', category: 'Transfer' })).toBe(false);
    expect(countsAsIncomeForCashflowKpi({ type: 'income', category: 'Transfer' })).toBe(false);
    expect(countsAsExpenseForCashflowKpi({ type: 'expense', category: 'Transfers' })).toBe(false);
    expect(countsAsIncomeForCashflowKpi({ type: 'income', category: 'Transfers' })).toBe(false);
  });

  it('keeps source-observed cash visible without claiming earned income, spending or internal transfer', () => {
    const heldIn = { type: 'income', category: SOURCE_MOVEMENT_CLASSIFICATION_HELD };
    const heldOut = { type: 'expense', category: SOURCE_MOVEMENT_CLASSIFICATION_HELD };
    expect(isSourceMovementClassificationHeld(heldIn)).toBe(true);
    expect(isInternalTransferTransaction(heldIn)).toBe(false);
    expect(isExcludedFromCashflowKpis(heldIn)).toBe(true);
    expect(countsAsIncomeForCashflowKpi(heldIn)).toBe(false);
    expect(countsAsExpenseForCashflowKpi(heldOut)).toBe(false);
    expect(countsAsIncomeForCashflowKpi({ type: 'income', category: 'Bonus' })).toBe(true);
  });

  it('includes normal income/expense in KPIs', () => {
    expect(countsAsExpenseForCashflowKpi({ type: 'expense', category: 'Groceries' })).toBe(true);
    expect(countsAsIncomeForCashflowKpi({ type: 'income', category: 'Salary' })).toBe(true);
  });

  it('excludes debt_payment from expense KPIs (card/loan paydown is not spending)', () => {
    expect(countsAsExpenseForCashflowKpi({ type: 'debt_payment', category: 'Transfer' })).toBe(false);
  });
});
