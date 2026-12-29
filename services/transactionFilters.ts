/**
 * Internal moves between your accounts (and cash↔brokerage legs that use the same categories).
 * `addTransfer` uses "Transfer"; recurring + some flows use "Transfers" — treat both as internal
 * so Income/Expenses/Net Flow on Transactions are not inflated by money that never left your world.
 */
import { isReconciliationLedgerCategory } from './reconciliation/constants';
import { isThirdPartyMemoCategory } from './thirdParty/reimbursements';
import {isVerifiedMerchantRefund} from './originalRefundAttribution';
import { isRewardsLedgerCategory } from './rewards/rewardsDomain';

export function isInternalTransferTransaction(t: {
  category?: string;
  type?: string;
}): boolean {
  const c = String(t.category ?? '').trim().toLowerCase();
  return c === 'transfer' || c === 'transfers';
}

export const EXCEPTIONAL_PRINCIPAL='Exceptional verified principal' as const;
export const EXCEPTIONAL_CANCELLED_PAYMENT='Exceptional cancelled payment' as const;
export function isExceptionalNeutral(t:{category?:string}):boolean{return [EXCEPTIONAL_PRINCIPAL,EXCEPTIONAL_CANCELLED_PAYMENT].some(c=>c.toLowerCase()===String(t.category??'').trim().toLowerCase());}
export const ARCHIVED_OWN_ACCOUNT_TRANSFER='Archived own-account transfer' as const;
export function isArchivedOwnAccountTransfer(t:{category?:string}):boolean{return String(t.category??'').trim().toLowerCase()===ARCHIVED_OWN_ACCOUNT_TRANSFER.toLowerCase();}
export const OWNER_REIMBURSEMENT_ORIGINAL_BILL_UNMATCHED = 'Reimbursement (original bill unmatched)' as const;
export function isOwnerReimbursementOriginalBillUnmatched(t:{category?:string}):boolean{return String(t.category??'').trim().toLowerCase()===OWNER_REIMBURSEMENT_ORIGINAL_BILL_UNMATCHED.toLowerCase();}
export const SOURCE_MOVEMENT_CLASSIFICATION_HELD = 'Source movement (classification held)' as const;
export function isSourceMovementClassificationHeld(t: { category?: string }): boolean {
  return String(t.category ?? '').trim().toLowerCase() === SOURCE_MOVEMENT_CLASSIFICATION_HELD.toLowerCase();
}

export function isRetirementProviderNeutral(t:{category?:string}):boolean{if((t as {retirementMixedBudgetExcluded?:boolean}).retirementMixedBudgetExcluded===true)return true;return ['verified retirement contribution','verified retirement principal refund','verified retirement withdrawal'].includes(String(t.category??'').trim().toLowerCase());}
function normalizedTxType(t: { type?: string }): string {
  return String(t.type ?? '').trim().toLowerCase();
}

/** Ledger rows that adjust book balances without representing income/expense/savings cashflow. */
export function isExcludedFromCashflowKpis(t: { category?: string; type?: string }): boolean {
  return (
    isThirdPartyMemoCategory(t.category) ||
    isRetirementProviderNeutral(t) || isVerifiedMerchantRefund(t) || isExceptionalNeutral(t) ||
    isArchivedOwnAccountTransfer(t) ||
    isOwnerReimbursementOriginalBillUnmatched(t) ||
    isSourceMovementClassificationHeld(t) ||
    isReconciliationLedgerCategory(t.category) ||
    isRewardsLedgerCategory(t.category) ||
    isInternalTransferTransaction(t)
  );
}

export function countsAsExpenseForCashflowKpi(t: {
  type?: string;
  category?: string;
}): boolean {
  /** Card/loan payments recorded as `debt_payment` are not “spending” for budget/cashflow KPIs. */
  if (normalizedTxType(t) === 'debt_payment') return false;
  if (isRetirementProviderNeutral(t) || isVerifiedMerchantRefund(t) || isExceptionalNeutral(t) || isArchivedOwnAccountTransfer(t) || isOwnerReimbursementOriginalBillUnmatched(t) || isThirdPartyMemoCategory(t.category) || isSourceMovementClassificationHeld(t) || isReconciliationLedgerCategory(t.category)) return false;
  if (isRewardsLedgerCategory(t.category)) return false;
  return normalizedTxType(t) === 'expense' && !isInternalTransferTransaction(t);
}

/** Income with category Transfer/Transfers is treated as an internal move, not earned cashflow. */
export function countsAsIncomeForCashflowKpi(t: {
  type?: string;
  category?: string;
}): boolean {
  if (isRetirementProviderNeutral(t) || isVerifiedMerchantRefund(t) || isExceptionalNeutral(t) || isArchivedOwnAccountTransfer(t) || isOwnerReimbursementOriginalBillUnmatched(t) || isThirdPartyMemoCategory(t.category) || isSourceMovementClassificationHeld(t) || isReconciliationLedgerCategory(t.category)) return false;
  if (isRewardsLedgerCategory(t.category)) return false;
  return normalizedTxType(t) === 'income' && !isInternalTransferTransaction(t);
}
