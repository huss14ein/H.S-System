import { describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { canPostTransactionToAccount } from '../services/dataQuality/accountPostingPolicy';

const read = (rel: string) => readFileSync(join(process.cwd(), rel), 'utf8');

describe('canPostTransactionToAccount', () => {
  it('allows credit accounts even when type casing is inconsistent and balance is zero', () => {
    const out = canPostTransactionToAccount({
      id: 'cc-1',
      type: 'credit' as any,
      balance: 0,
    });
    expect(out.allowed).toBe(true);
  });

  it('blocks expenses on non-credit zero-balance accounts', () => {
    const out = canPostTransactionToAccount(
      {
        id: 'chk-1',
        type: 'Checking',
        balance: 0,
      },
      { transactionType: 'expense', category: 'Food & Dining' },
    );
    expect(out.allowed).toBe(false);
    expect(out.reason).toMatch(/Expenses are blocked/i);
  });

  it('blocks expenses on zero-balance Savings', () => {
    const out = canPostTransactionToAccount(
      { id: 'sav-1', type: 'Savings', balance: 0 },
      { transactionType: 'expense', category: 'Shopping' },
    );
    expect(out.allowed).toBe(false);
  });

  it('allows income (salary) onto zero/negative checking so accounts can be funded', () => {
    const zero = canPostTransactionToAccount(
      { id: 'chk-1', type: 'Checking', balance: 0 },
      { transactionType: 'income', category: 'Income' },
    );
    expect(zero.allowed).toBe(true);

    const negative = canPostTransactionToAccount(
      { id: 'chk-1', type: 'Checking', balance: -50 },
      { transactionType: 'income', category: 'Salary' },
    );
    expect(negative.allowed).toBe(true);
  });

  it('allows inbound transfer income onto zero-balance checking', () => {
    const out = canPostTransactionToAccount(
      { id: 'chk-1', type: 'Checking', balance: 0 },
      { transactionType: 'income', category: 'Transfer' },
    );
    expect(out.allowed).toBe(true);
  });

  it('blocks outgoing transfer expense from zero-balance checking', () => {
    const out = canPostTransactionToAccount(
      { id: 'chk-1', type: 'Checking', balance: 0 },
      { transactionType: 'expense', category: 'Transfer' },
    );
    expect(out.allowed).toBe(false);
  });

  it('allows expenses when checking balance is positive', () => {
    const out = canPostTransactionToAccount(
      { id: 'chk-1', type: 'Checking', balance: 100 },
      { transactionType: 'expense', category: 'Food & Dining' },
    );
    expect(out.allowed).toBe(true);
  });

  it('allows reconciliation adjustment onto zero-balance checking', () => {
    const out = canPostTransactionToAccount(
      { id: 'chk-1', type: 'Checking', balance: 0 },
      { transactionType: 'income', category: 'Reconciliation Adjustment' },
    );
    expect(out.allowed).toBe(true);
  });

  it('allows opening-balance reconcile category even typed as expense on zero balance', () => {
    const out = canPostTransactionToAccount(
      { id: 'chk-1', type: 'Checking', balance: 0 },
      { transactionType: 'expense', category: 'Opening Balance' },
    );
    expect(out.allowed).toBe(true);
  });

  it('blocks expense when transaction type is omitted on zero-balance checking', () => {
    const out = canPostTransactionToAccount({
      id: 'chk-1',
      type: 'Checking',
      balance: 0,
    });
    expect(out.allowed).toBe(false);
  });

  it('rejects missing account', () => {
    const out = canPostTransactionToAccount(undefined, {
      transactionType: 'income',
      category: 'Salary',
    });
    expect(out.allowed).toBe(false);
    expect(out.reason).toMatch(/Account not found/i);
  });
});

describe('accountPostingPolicy wiring (DataContext)', () => {
  it('gates addTransaction and updateTransaction before writes; Apply recurring checks success', () => {
    const ctx = read('context/DataContext.tsx');
    expect(ctx).toContain('canPostTransactionToAccount');
    expect(ctx).toContain("transactionType: transaction.type === 'income' ? 'income' : 'expense'");
    expect(ctx).toMatch(/Promise<boolean>/);
    expect(ctx).toContain('if (!ok) return { applied: false, skipped: true }');
    expect(ctx).toContain("if (!ok) throw new Error('Recurring transaction not confirmed')");
    expect(ctx).toContain('!isExpectedOnlyRecurringExpense(r)');
    expect(ctx).toContain('!rule.enabled||isExpectedOnlyRecurringExpense(rule)');
    // Ordinary corrections use the atomic server policy before any system-only raw fallback.
    const update=ctx.slice(ctx.indexOf('const updateTransaction = async'),ctx.indexOf('const deleteTransaction = async'));
    const guard=update.indexOf('if(!opts?.system)');
    const rpcIdx=update.indexOf("rpc('apply_my_manual_ledger_transition'");
    const rawIdx=update.indexOf('.update(variants[i])');
    expect(guard).toBeGreaterThan(-1);
    expect(rpcIdx).toBeGreaterThan(guard);
    expect(rawIdx).toBeGreaterThan(rpcIdx);
    expect(update.slice(rpcIdx,rawIdx)).toContain("if(r.error||!r.data?.status)");
    expect(update.slice(rpcIdx,rawIdx)).toContain('return true;');
    const sql=read('supabase/test-only/finova_manual_dated_ledger.sql');
    const edit=sql.slice(sql.indexOf("if r.operation not in('income','expense')"));
    const accountCheck=edit.indexOf('perform public.finova_manual_account(u,aid,dt)');
    const applyDelta=edit.indexOf('perform public.finova_manual_delta(u,aid,newamt-t.amount,dt)');
    const rawEdit=edit.indexOf('update public.transactions set date=dt');
    expect(accountCheck).toBeGreaterThan(-1);
    expect(applyDelta).toBeGreaterThan(accountCheck);
    expect(rawEdit).toBeGreaterThan(applyDelta);
    expect(sql).toContain("a.type not in('Checking','Savings','Cash','Credit')");
    expect(sql).toContain("a.type<>'Credit' and newbal<0");
    expect(sql).toContain('Credit liability mirror differs; reconcile first');
    expect(edit).toContain("'Card repayment is a transfer'");
  });

  it('skips balance posting policy for system SMS/statement imports (addTransaction + addTransfer)', () => {
    const ctx = read('context/DataContext.tsx');
    const addIdx = ctx.indexOf('const addTransaction = async');
    const addSlice = ctx.slice(addIdx, addIdx + 2500);
    expect(addSlice).toContain("Statement/SMS system imports reflect bank history");
    expect(addSlice).toMatch(/if\s*\(!\(opts as \{ system\?: boolean \}[\s\S]*?\)\?\.system\)\s*\{[\s\S]*?canPostTransactionToAccount/);

    const xferIdx = ctx.indexOf('const addTransfer = async');
    const xferSlice = ctx.slice(xferIdx, xferIdx + 2200);
    expect(xferSlice).toContain('SMS/statement system imports may replay history');
    expect(xferSlice).toMatch(/if\s*\(!\(opts as \{ system\?: boolean \}[\s\S]*?\)\?\.system\)\s*\{[\s\S]*?canPostTransactionToAccount/);

    const stmt = read('pages/StatementUpload.tsx');
    expect(stmt).toContain('confirm_my_exact_source_intake');
    expect(stmt).not.toContain('{ system: true }');
    expect(read('supabase/test-only/finova_exact_statement_intake.sql')).toContain('create_my_manual_ledger_event');
  });
});
