/**
 * E2E wiring: Statement Upload SMS + categorize → import, and realized P/L system surfaces.
 */
import { describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { categorizeImportedTransaction } from '../services/importTransactionCategorization';
import { planStatementImport, type StatementImportContext } from '../services/statementImportPrepare';
import { resolveDuplicateHoldingsGroup } from '../services/holdingsDedupe';
import type { Holding, Transaction } from '../types';

const read = (rel: string) => readFileSync(join(process.cwd(), rel), 'utf8');

describe('statementUploadImportCompletion', () => {
  it('source screen uses local exact parser and two explicit owner confirmations', () => {
    const stmt = read('pages/StatementUpload.tsx');
    const sql = read('supabase/test-only/finova_exact_statement_intake.sql');
    expect(stmt).toContain('parseExactStatementFile');
    expect(stmt).toContain('parseExactSms');
    expect(stmt).toContain('focus-sms-tab');
    expect(stmt).toContain('financialMonthKeyFromTransactionDate');
    expect(stmt).toContain('budgetCategoriesForTransactionDate');
    expect(stmt).toContain('preview_my_exact_source_intake');
    expect(stmt).toContain('confirm_my_exact_source_intake');
    expect(stmt).toContain('p_confirm:true');
    expect(stmt).toContain('account_hint:_hint,peer_hint:_peer');
    expect(stmt).not.toMatch(/commitParsedStatementFromUpload|addTransaction|addTransfer|invokeAI/);
    expect(sql).toContain('create_my_manual_ledger_event');
    expect(sql).toContain('row_sha');
    expect(sql).toContain('reference_sha');
    expect(sql).toContain('prior_observation_id');
  });

  it('SMS parser merchant-aware dedupe + amount-aware categories', () => {
    const parser = read('services/statementParser.ts');
    expect(parser).toContain('smsDedupeDescriptionKey');
    expect(parser).toContain('inferCategoryForSignedAmount');
    expect(parser).toContain('inferImportTransactionCategory');
    expect(parser).toContain('classifySmsIsDebit');
    expect(parser).toContain('إجمالي');
    expect(parser).toContain('المبلغ\\s*المستحق');
    expect(parser).toContain('isSmsTrailingMetaLine');
    expect(parser).toContain('cleanSmsMerchantLabel');
    expect(parser).toContain('pruneSmsSatelliteTransactions');
    expect(parser).toContain('applySmsAccountRouting');
    expect(parser).toContain('mergeSmsTransferMetaFromGroup');
    expect(parser).toContain('sms:kind=(?:atm|cc_payment|account_transfer(?:_in)?)');
    expect(parser).not.toMatch(/const key = `\$\{date\}\|\$\{mag\}`;/);
  });

  it('explicit source account, native suffix and no unsafe import override', () => {
    const stmt = read('pages/StatementUpload.tsx');
    const sql = read('supabase/test-only/finova_exact_statement_intake.sql');
    expect(stmt).toContain('Source account (confirm actual origin)');
    expect(stmt).toContain('Source suffix:');
    expect(stmt).not.toContain('import anyway');
    expect(sql).toContain('account_hint_sha');
    expect(sql).toContain('source_account_kind');
    expect(read('pages/Accounts.tsx')).toContain('lastFourDigits');
  });

  it('planStatementImport does not reject expenses missing budgetCategory', () => {
    const ctx: StatementImportContext = {
      accounts: [{ id: 'acc-1', name: 'Checking', type: 'Checking', balance: 0, currency: 'SAR' } as any],
      portfolios: [],
      existingBankTransactions: [],
      existingInvestmentTransactions: [],
      sarPerUsd: 3.75,
      preferredAccountId: 'acc-1',
    };
    const rows: Transaction[] = [
      {
        id: 't1',
        date: '2026-04-08',
        description: 'CAFE NERO',
        amount: -50,
        category: 'Food & Dining',
        accountId: 'acc-1',
        type: 'expense',
        status: 'Approved',
      },
      {
        id: 't2',
        date: '2026-04-08',
        description: 'JARIR BOOK',
        amount: -50,
        category: 'Shopping',
        accountId: 'acc-1',
        type: 'expense',
        status: 'Approved',
      },
    ];
    const plan = planStatementImport({
      bankTransactions: rows,
      investmentTransactions: [],
      selectedIndices: new Set([0, 1]),
      duplicateIndices: new Set(),
      ctx,
    });
    expect(plan.importableBankRows.length).toBe(2);
    expect(plan.skippedValidation).toBe(0);
  });

  it('categorizeImportedTransaction prefers history merchant budget', () => {
    const mapped = categorizeImportedTransaction(
      { type: 'expense', description: 'STARBUCKS RIYADH', amount: -22, category: 'Uncategorized' },
      {
        budgetCategoryNames: ['Food & Dining', 'Shopping'],
        userHistory: [
          {
            id: 'h',
            type: 'expense',
            description: 'STARBUCKS OLAYA',
            amount: -18,
            category: 'Food & Dining',
            budgetCategory: 'Food & Dining',
            accountId: 'a',
            date: '2026-01-01',
            status: 'Approved',
          },
        ],
      },
    );
    expect(mapped.budgetCategory).toBe('Food & Dining');
  });

  it('shell + palette + pageActions route SMS and realized P/L sync', () => {
    expect(read('utils/pageActions.ts')).toContain("page === 'Statement Upload'");
    expect(read('utils/pageActions.ts')).toContain('focus-sms-tab');
    expect(read('utils/pageActions.ts')).toContain('sync-realized-pnl');
    expect(read('components/AuthenticatedAppShell.tsx')).toContain("case 'Statement Upload'");
    expect(read('components/CommandPalette.tsx')).toContain('Paste bank SMS transactions');
    expect(read('components/CommandPalette.tsx')).toContain('Review realized P/L (verification pending)');
    expect(read('pages/Investments.tsx')).toContain("pageAction === 'sync-realized-pnl'");
    expect(read('context/DataContext.tsx')).toContain('backfillRealizedPnLForAllPortfolios');
  });

  it('duplicate holdings merge preserves realized PnL carrier', () => {
    const closed: Holding = {
      id: 'h-closed',
      symbol: 'AAPL',
      quantity: 0,
      avgCost: 0,
      currentValue: 0,
      realizedPnL: 250,
      zakahClass: 'Zakatable',
    };
    const ghost: Holding = {
      id: 'h-ghost',
      symbol: 'AAPL',
      quantity: 0,
      avgCost: 0,
      currentValue: 0,
      realizedPnL: 0,
      zakahClass: 'Zakatable',
    };
    const resolved = resolveDuplicateHoldingsGroup({
      holdings: [ghost, closed],
      portfolioId: 'pf1',
      symbol: 'AAPL',
      transactions: [],
    });
    expect(resolved.keep.realizedPnL).toBe(250);
    expect(resolved.deleteIds).toContain('h-ghost');
  });

  it('history cannot use fuzzy AI reconciliation to mutate original source', () => {
    const src = read('context/StatementProcessingContext.tsx');
    expect(src).not.toContain('invokeAI');
    expect(src).not.toContain('dateMatch && amountMatch && descSimilarity');
    expect(read('supabase/test-only/finova_exact_statement_intake.sql')).toContain('reference_sha');
    expect(read('pages/StatementHistoryView.tsx')).toContain('ExactSourceIntakeHistory');
  });
});
