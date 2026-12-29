import {isVerifiedCompleteCardEconomicSource} from '../completeCardEconomicSource';
import {exactBankCents,isVerifiedCompleteBankEconomicSource} from '../completeBankEconomicSource';
import type { Account, Transaction } from '../../types';
import { resolveTransactionAccountId } from '../../utils/wealthScope';

/**
 * Net effect of all recorded transactions on this account (income +, expense −).
 * Transfers post as expense on source and income on destination, so nets are consistent.
 * Matches both `accountId` and `account_id` so dismiss fingerprints stay stable after hydrate.
 */
export function isApprovedLedgerTransaction(t: Pick<Transaction,'status'>):boolean {return String(t.status??'Approved').trim().toLowerCase()==='approved';}

export function transactionNetForAccount(accountId: string, transactions: Transaction[]): number {
  const id = String(accountId ?? '').trim();
  if (!id) return 0;
  return (transactions || []).reduce((sum, t) => {
    if (resolveTransactionAccountId(t) !== id || !isApprovedLedgerTransaction(t)) return sum;
    return sum + (Number(t.amount) || 0);
  }, 0);
}

export interface CashAccountReconciliation {
  accountId: string;
  transactionNet: number;
  storedBalance: number;
  drift: number;
  txCount: number;
  /** True when drift is large enough to warrant user attention. */
  showWarning: boolean;
  sourceOpeningBalance?: number;
  expectedLedgerBalance?: number;
  sourceEvidenceStale?: boolean;
}

export interface CreditAccountReconciliation {
  accountId: string;
  transactionNet: number;
  storedBalance: number;
  drift: number;
  txCount: number;
  reversalLikeCount: number;
  disputedLikeCount: number;
  sourceOpeningBalance?:number;
  expectedLedgerBalance?:number;
  sourceNeutralObservation?:number;
  sourceEvidenceStale?:boolean;
  /** True when drift is large enough to warrant user attention. */
  showWarning: boolean;
}

/**
 * Compare stored cash-account balance to the sum of linked transactions.
 * Drift often indicates opening balance not entered, missing/partial history, or manual balance edits.
 */
export function reconcileCashAccountBalance(
  account: Pick<Account, 'id' | 'type' | 'balance' | 'reviewedCompleteBankSource'>,
  transactions: Transaction[]
): CashAccountReconciliation | null {
  if (account.type !== 'Checking' && account.type !== 'Savings') return null;

  const id = account.id;
  const relevant = (transactions || []).filter((t) => resolveTransactionAccountId(t) === id && isApprovedLedgerTransaction(t));
  const txCount = relevant.length;
  const storedBalance = Number(account.balance) || 0;
  const source=account.reviewedCompleteBankSource;
  if(isVerifiedCompleteBankEconomicSource(source)&&source.account_id===id){
    const opening=exactBankCents(source.opening),closing=exactBankCents(source.closing),balance=exactBankCents(account.balance);
    const amounts=relevant.map(t=>exactBankCents(t.amount));
    if(opening!==undefined&&closing!==undefined&&balance!==undefined&&amounts.every((x):x is bigint=>x!==undefined)){
      if(source.economic_rows&&source.historical_basis_rows){
        const expectedRows=[...source.economic_rows,...source.historical_basis_rows],ids=new Map(expectedRows.map(r=>[r.id,r])),economicIds=new Set(source.economic_rows.map(r=>r.id));
        const matched=new Set<string>();let exact=relevant.length===expectedRows.length;let net=0n;
        for(const t of relevant){const r=ids.get(t.id);if(!r||matched.has(t.id)||exactBankCents(t.amount)!==BigInt(r.amount_minor)||String(t.date).slice(0,10)!==r.date||(!economicIds.has(t.id)&&String(t.category)!==r.category)){exact=false;continue;}matched.add(t.id);if(economicIds.has(t.id))net+=BigInt(r.amount_minor);}
        // Source opening may NOT suppress newly changed/missing/extra raw transactions.
        if(exact&&matched.size===expectedRows.length&&net===BigInt(source.approved_ledger_net_minor!)&&opening+net===closing&&balance===closing)return {accountId:id,transactionNet:Number(net)/100,storedBalance,drift:0,txCount:source.economic_rows.length,showWarning:false,sourceOpeningBalance:Number(opening)/100,expectedLedgerBalance:Number(closing)/100,sourceEvidenceStale:false};
        const rawNet=amounts.reduce((a,b)=>a+b,0n);return {accountId:id,transactionNet:Number(rawNet)/100,storedBalance,drift:Number(balance-rawNet)/100,txCount,showWarning:true,sourceEvidenceStale:true};
      }
      const net=amounts.reduce((a,b)=>a+b,0n),expected=opening+net,drift=balance-expected;
      const sourceStillExact=relevant.length===source.source_count&&expected===closing&&balance===closing;
      return {accountId:id,transactionNet:Number(net)/100,storedBalance,drift:Number(drift)/100,txCount,showWarning:!sourceStillExact||drift!==0n,sourceOpeningBalance:Number(opening)/100,expectedLedgerBalance:Number(expected)/100,sourceEvidenceStale:!sourceStillExact};
    }
  }
  const transactionNet = transactionNetForAccount(id, transactions);
  const drift = storedBalance - transactionNet;

  const scale = Math.max(Math.abs(storedBalance), Math.abs(transactionNet), 500);
  const threshold = Math.max(25, 0.015 * scale);
  const showWarning = txCount >= 1 && Math.abs(drift) > threshold;

  return {
    accountId: id,
    transactionNet,
    storedBalance,
    drift,
    txCount,
    showWarning,
  };
}

/**
 * Credit-card ledger reconciliation:
 * - includes all transactions linked to the credit account id
 * - permits negative balances (debt)
 * - flags potential reversal/dispute rows for review workflows
 */
export function reconcileCreditAccountBalance(
  account: Pick<Account, 'id' | 'type' | 'balance' | 'reviewedCompleteCardSource'>,
  transactions: Transaction[]
): CreditAccountReconciliation | null {
  if (account.type !== 'Credit') return null;

  const id = account.id;
  const relevant = (transactions || []).filter((t) => resolveTransactionAccountId(t) === id && isApprovedLedgerTransaction(t));
  const txCount = relevant.length;
  const storedBalance = Number(account.balance) || 0;
  const reversalLikeCount = relevant.filter((t) => /reversal|reversed|chargeback|void/i.test(String(t.description || ''))).length;
  const disputedLikeCount = relevant.filter((t) => /dispute|disputed|fraud|unauthori[sz]ed/i.test(String(t.description || ''))).length;
  const source=account.reviewedCompleteCardSource;
  if(isVerifiedCompleteCardEconomicSource(source)&&source.account_id===id){
    const excluded=new Set(source.excluded_observation_ids||[]);
    const excludedRows=relevant.filter(t=>excluded.has(t.id));
    const eligible=relevant.filter(t=>!excluded.has(t.id));
    const exclusionExact=excludedRows.length===excluded.size&&excludedRows.every(t=>String(t.category||'').toLowerCase()==='reconciliation adjustment');
    const balance=exactBankCents(account.balance),amounts=eligible.map(t=>exactBankCents(t.amount));
    if(balance!==undefined&&amounts.every((x):x is bigint=>x!==undefined)){
      const opening=-BigInt(source.opening_minor),neutral=-BigInt(source.unclassified_observed_difference_minor),net=amounts.reduce((a,b)=>a+b,0n),expected=opening+net+neutral,drift=balance-expected;
      const sourceStillExact=net===BigInt(source.approved_ledger_net_minor)&&balance===BigInt(source.current_balance_minor)&&eligible.length===source.canonical_groups&&exclusionExact&&expected===balance;
      return {accountId:id,transactionNet:Number(net)/100,storedBalance,drift:Number(drift)/100,txCount:eligible.length,reversalLikeCount,disputedLikeCount,showWarning:!sourceStillExact||drift!==0n,sourceOpeningBalance:Number(opening)/100,sourceNeutralObservation:Number(neutral)/100,expectedLedgerBalance:Number(expected)/100,sourceEvidenceStale:!sourceStillExact};
    }
  }
  const transactionNet = transactionNetForAccount(id, transactions);
  const drift = storedBalance - transactionNet;

  const scale = Math.max(Math.abs(storedBalance), Math.abs(transactionNet), 500);
  const threshold = Math.max(25, 0.015 * scale);
  const showWarning = txCount >= 1 && Math.abs(drift) > threshold;

  return {
    accountId: id,
    transactionNet,
    storedBalance,
    drift,
    txCount,
    reversalLikeCount,
    disputedLikeCount,
    showWarning,
  };
}
