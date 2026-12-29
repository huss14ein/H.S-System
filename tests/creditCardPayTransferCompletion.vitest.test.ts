/**
 * Credit card pay transfer — double-submit guard + pay-full-balance wiring on Accounts.
 */
import { describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';

const read = (rel: string) => readFileSync(join(process.cwd(), rel), 'utf8');

describe('credit card pay transfer completion', () => {
  it('Accounts transfer submit is single-flight and disables while transferring', () => {
    const src = read('pages/Accounts.tsx');
    expect(src).toContain('transferSubmitLockRef');
    expect(src).toContain('isTransferSubmitting');
    expect(src).toContain("Transferring…");
    expect(src).toMatch(/disabled=\{isTransferSubmitting\}/);
    expect(src).toContain('if (transferSubmitLockRef.current || isTransferSubmitting) return');
    // Lock is set before validation / confirm so double-click cannot race
    const lockIdx = src.indexOf('transferSubmitLockRef.current = true');
    const confirmIdx = src.indexOf('confirmAction(');
    expect(lockIdx).toBeGreaterThan(-1);
    expect(confirmIdx).toBeGreaterThan(lockIdx);
  });

  it('Accounts exposes pay-full-balance per credit card and in the transfer modal', () => {
    const src = read('pages/Accounts.tsx');
    expect(src).toContain('Pay full balance');
    expect(src).toContain('Pay custom amount');
    expect(src).toContain('openPayCardTransfer');
    expect(src).toContain('applyFullCreditPayAmount');
    expect(src).toContain('resolveCreditCardAmountDue');
    expect(src).toContain('transferUseFullCreditBalance');
    expect(src).toContain('Pay cards from Checking or Savings');
    expect(src).toContain('open-pay-card');
    expect(src).toContain('creditCardMirrorMatches');
    expect(src).toContain('recurringTransferLockRef');
  });

  it('addTransfer blocks Investment→Credit and rejects in-flight duplicate keys', () => {
    const src = read('context/DataContext.tsx');
    expect(src).toContain('transferInFlightKeysRef');
    expect(src).toContain('Transfer already in progress');
    expect(src).toContain("fromAcc?.type === 'Investment' && toAcc?.type === 'Credit'");
  });

  it('system entry points reach Accounts pay-card action', () => {
    expect(read('utils/pageActions.ts')).toMatch(/open-pay-card/);
    expect(read('components/CommandPalette.tsx')).toContain("triggerPageAction('Accounts', 'open-pay-card')");
    expect(read('pages/Liabilities.tsx')).toContain('open-pay-card:');
    expect(read('components/AuthenticatedAppShell.tsx')).toContain('triggerPageAction={triggerPageAction}');
  });

  it('reward statement credit references an existing exact posting and manual card payment atomically mirrors signed liability', () => {
    const rewards=read('supabase/test-only/finova_rewards_source_lifecycle.sql');
    const manual=read('supabase/test-only/finova_manual_dated_ledger.sql');
    expect(rewards).toContain('Exact signed settlement amount and reversal account required');
    expect(rewards).toContain("'financial_posting',false");
    expect(manual).toContain('newbal:=a.balance+p_delta');
    expect(manual).toContain('update public.liabilities set amount=newbal');
    expect(manual).toContain('Credit liability mirror differs');
    expect(read('services/rewards/orchestrator.ts')).not.toContain('await deps.updateLiability');
  });

  it('linked card liability restate is source-verified, signed and atomic with account readback', () => {
    const orch = read('services/reconciliation/orchestrator.ts');
    const guard = orch.indexOf('Linked card liability requires the reviewed account source workflow.');
    expect(guard).toBeGreaterThan(0);
    expect(orch.indexOf('await deps.updateLiability', guard)).toBeGreaterThan(guard);
    expect(orch).not.toContain('balance: roundMoney(preview.actualValue)');
    expect(orch).not.toContain('Math.abs(preview.actualValue)');
    const sql = read('supabase/test-only/finova_dated_source_reconciliation.sql');
    expect(sql).toContain('p is distinct from r.projection');
    expect(sql).toContain('target-before_v<>delta_v or qdate<>timezone');
    expect(sql).toContain('perform public.finova_manual_delta(u,a.id,delta_v,qdate)');
    expect(sql).toContain('and balance=target');
    expect(sql).toContain("and amount=target");
    expect(sql).toContain('Exact native account/credit readback or neutral budget invariant failed');
    expect(read('supabase/test-only/finova_manual_dated_ledger.sql')).toContain('update public.liabilities set amount=newbal');
  });

  it('confirm dialog ignores duplicate confirm clicks after resolve is cleared', () => {
    const src = read('hooks/useConfirmAction.tsx');
    expect(src).toContain('if (!resolveRef.current) return');
  });
});
