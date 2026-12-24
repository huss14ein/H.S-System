import { describe, expect, it } from 'vitest';
import { exactMinorUnits, minorUnitsToExactAmount, exactBookedCashDelta } from '../utils/exactBookedCash';
import { parseReconcileActualBalanceInput, previewCashAccountReconcile } from '../services/reconciliation/preview';
import { buildCashReconcileLedgerTransaction, buildBrokerCashReconcileInvestmentRow } from '../services/reconciliation/cashDelta';
import { assertCanReverseAdjustment, reverseTargets } from '../services/reconciliation/reverse';
import { buildIdempotencyKey } from '../services/reconciliation/idempotency';
import type { Account } from '../types';
import type { ReconciliationAdjustment } from '../services/reconciliation/types';

const account = {id:'synthetic',name:'Synthetic checking',type:'Checking',currency:'SAR',balance:100.05} as Account;
const run = (before: number, actual: number, type: Account['type'] = 'Checking') =>
  previewCashAccountReconcile({account:{...account,type,balance:before},actualValue:actual,reason:'Synthetic statement'});

describe('exact booked-cash reconciliation preflight', () => {
  it('uses integer minor units and validates exact numeric boundaries', () => {
    expect(exactMinorUnits('100.0500')).toBe(10005n);
    expect(exactMinorUnits('-0.000')).toBe(0n);
    expect(exactMinorUnits('1.005')).toBeNull();
    expect(exactMinorUnits(0.1 + 0.2)).toBeNull();
    expect(exactMinorUnits(Infinity)).toBeNull();
    expect(exactMinorUnits(NaN)).toBeNull();
    expect(minorUnitsToExactAmount(9007199254740991n)).toBeNull();
    expect(exactBookedCashDelta(0.1,0.3)).toBe(0.2);
    expect(exactBookedCashDelta(-100.05,-100.01)).toBe(0.04);
  });
  it('rejects malformed or ambiguous statement text and sub-cent source values', () => {
    for (const raw of ['','NaN','Infinity','1,2','12,34.56','1,000,00','1.005','0.001','0.1.2','1e3','90071992547409.91']) {
      expect(parseReconcileActualBalanceInput(raw),raw).toBeNull();
    }
    expect(parseReconcileActualBalanceInput('-1,234.50')).toBe(-1234.5);
    expect(parseReconcileActualBalanceInput('0.000')).toBe(0);
    expect(parseReconcileActualBalanceInput('100.05000')).toBe(100.05);
  });
  it('blocks non-finite inputs, detected sub-cent balances and unsafe deltas, not noop', () => {
    for (const [before,actual] of [[100.05,NaN],[100.05,Infinity],[NaN,100.05],[100.005,100.01],[100.05,100.051],[0.1+0.2,0.3],[-90071992547409.9,90071992547409.9]]) {
      const p=run(before,actual);
      expect(p.blockedReason).toContain('exact booked');
      expect(p.noop).toBe(false);
      expect(p.impacts).toEqual([]);
      expect(Number.isNaN(p.delta)).toBe(true);
    }
  });
  it('exactly distinguishes zero and one-cent delta including negative card balance', () => {
    expect(run(100.05,100.05).noop).toBe(true);
    expect(run(100.05,100.06)).toMatchObject({delta:0.01,noop:false,beforeValue:100.05,actualValue:100.06});
    expect(run(-100.05,-100.01,'Credit')).toMatchObject({delta:0.04,noop:false});
    expect(run(100.05,0)).toMatchObject({delta:-100.05,noop:false});
  });
  it('rejects malformed deltas at posting builder boundary; confirmed cents preserved and idempotency stable', () => {
    const base = {account,mechanism:'reconcile_balance' as const,reason:'Synthetic statement'};
    expect(()=>buildCashReconcileLedgerTransaction({...base,delta:0.001})).toThrow(/Unrepresentable/);
    expect(()=>buildBrokerCashReconcileInvestmentRow({accountId:'p',delta:NaN,currency:'SAR',reason:'Synthetic statement'})).toThrow(/Unrepresentable/);
    expect(buildCashReconcileLedgerTransaction({...base,delta:-0.01})).toMatchObject({amount:-0.01,type:'expense'});
    expect(buildBrokerCashReconcileInvestmentRow({accountId:'p',delta:0.01,currency:'USD',reason:'Synthetic statement'})).toMatchObject({total:0.01,type:'deposit',currency:'USD'});
    const p=run(100.05,100.06),q=run(100.05,100.06);
    const keyArgs={userId:'synthetic',entityType:'account',entityId:'synthetic',effectiveDate:'2025-06-01',mechanism:'reconcile_balance',reason:'Synthetic statement',clientNonce:'fixed'};
    const k=buildIdempotencyKey({...keyArgs,delta:p.delta});
    expect(k).toContain('|0.0100|');
    expect(k).toBe(buildIdempotencyKey({...keyArgs,delta:q.delta}));
    expect(k).not.toBe(buildIdempotencyKey({...keyArgs,delta:0.02}));
    expect(()=>buildIdempotencyKey({...keyArgs,delta:0.001})).toThrow(/Unrepresentable/);
  });
  it('rejects legacy sub-cent or inconsistent cash reversal audit without guessing', () => {
    const adj={entityType:'account',beforeValue:100.05,actualValue:100.06,delta:0.01,status:'applied'} as ReconciliationAdjustment;
    expect(assertCanReverseAdjustment(adj)).toBeNull();
    expect(reverseTargets(adj).delta).toBe(-0.01);
    for (const bad of [{...adj,delta:0.001},{...adj,delta:0.02},{...adj,beforeValue:100.051}]) {
      expect(assertCanReverseAdjustment(bad)).toMatch(/review source evidence/);
      expect(()=>reverseTargets(bad)).toThrow(/review source evidence/);
    }
  });
});
