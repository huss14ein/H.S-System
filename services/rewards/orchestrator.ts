/**
 * Legacy compatibility types only. Client multi-step rewards mutations are retired:
 * the source-backed server RPC transaction is the sole mutation path.
 */
import type {Account,FinancialData,InvestmentTransaction,Liability,RewardsAccount,RewardsTransaction,Transaction} from '../../types';
import {normalizeRewardsAccount,normalizeRewardsTransaction} from './rewardsDomain';
export type RewardsRedeemTarget =
  | { kind: 'non_ledger'; note?: string }
  | { kind: 'statement_credit'; accountId: string; liabilityId?: string | null }
  | { kind: 'cash_deposit'; accountId: string }
  | { kind: 'broker_deposit'; accountId: string; portfolioId?: string | null };

export interface RewardsOrchestratorDeps {
  db: {
    from: (table: string) => any;
  };
  userId: string;
  getData: () => FinancialData | null;
  applyFinancialDataPatch: (fn: (prev: FinancialData) => FinancialData) => void;
  addTransaction: (tx: Transaction) => Promise<void>;
  updateAccount: (acc: Account, opts?: { fromTransactionDelta?: boolean }) => Promise<void>;
  updateLiability?: (l: Liability) => Promise<void>;
  addInvestmentTransaction?: (tx: InvestmentTransaction) => Promise<void>;
  deleteTransaction?: (transactionId: string) => Promise<void>;
  deleteInvestmentTransaction?: (transactionId: string) => Promise<void>;
  toast?: (msg: string, type?: 'success' | 'error' | 'info' | 'warning') => void;
  canMutate: boolean;
}


const held=()=>({ok:false,error:'Legacy client mutation held; use the exact source-backed Rewards page.'} as const);
export async function createRewardsAccount(_deps:RewardsOrchestratorDeps,_input:unknown){return held();}
export async function postRewardsLedgerEvent(_deps:RewardsOrchestratorDeps,_input:unknown){return held();}
export async function redeemRewards(_deps:RewardsOrchestratorDeps,_input:unknown){return held();}
export async function reverseRewardsRedemption(_deps:RewardsOrchestratorDeps,_input:unknown){return held();}
export async function transferRewards(_deps:RewardsOrchestratorDeps,_input:unknown){return held();}
export function normalizeRewardsAccountsFromRows(rows: unknown[]): RewardsAccount[] {
  return (rows ?? []).map((r) => normalizeRewardsAccount(r as Record<string, unknown>));
}

export function normalizeRewardsTransactionsFromRows(rows: unknown[]): RewardsTransaction[] {
  return (rows ?? []).map((r) => normalizeRewardsTransaction(r as Record<string, unknown>));
}
