import {describe,it,expect} from 'vitest';
import {parseNativeNontradePlan} from '../services/nativeNontradePlan';
import {projectVerifiedNativeNontrade} from '../services/verifiedNativeNontrade';
const uuid=(n:number)=>'11111111-1111-4111-8111-'+String(n).padStart(12,'0');
const root={id:uuid(1),account_id:uuid(2),portfolio_id:uuid(3),anchor_id:uuid(4),expected_cash:'100.12345',source_start:'2025-01-01',source_end:'2025-12-31',source_statement_close:'100.01',scope_kind:'explicit_reviewed_nontrade_event_window_not_statement_header',native_currency:'SAR',reference_fx:'3.75',manifest_hash:'b'.repeat(64)};
const receipt={kind:'dividend_receipt',legacy_transaction_id:uuid(5),source_hash:'a'.repeat(64),symbol:'SYN',source_date:'2025-01-03',expected_date:'2025-01-03',expected_total:'1',expected_currency:'USD',expected_type:'dividend',expected_updated_at:'2025-02-01T00:00:00.000000Z',source_basis:'native_statement_receipt_not_gross_entitlement',source_receipt_sar:'3.75'};
const fact={...receipt,batch_id:root.id,row_freshness:'exact_prior_row',native_currency:'SAR',quality:'source_receipt_reference_matched',legacy_reference_sar:'3.75',source_minus_legacy_reference_sar:'0'};
const cost={kind:'trade_fee_vat',legacy_transaction_id:uuid(6),source_hash:'c'.repeat(64),symbol:'SYN',source_date:'2025-01-03',expected_date:'2025-01-03',expected_type:'buy',row_freshness:'exact_prior_row',batch_id:root.id,native_currency:'SAR',quality:'explicit_separate_trade_cost_source',source_basis:'explicit_separate_fee_vat_statement_lines',trade_cash_basis:'gross_excludes_separate_fee_vat',trade_source_hash:'d'.repeat(64),fee_component_identity:'e'.repeat(64),vat_component_identity:'f'.repeat(64),source_fee_sar:'0.12345',source_vat_sar:'0.00678',source_gross_sar:'100',source_reported_trade_cash_sar:'100',source_net_signed_sar:'-100.13023'};
const project=(facts:unknown[])=>projectVerifiedNativeNontrade({accountId:root.account_id,portfolioId:root.portfolio_id,serverEvidence:{facts,batches:[{id:root.id,source_end:'2025-12-31',summary:{source_statement_close_sar:'100.01',current_available_cash_sar:'100.12345',difference_current_available_minus_statement_close_sar:'0.11345'}}]}});
describe('sanitized native evidence preview',()=>{
 it('accepts exact source decimals; rejects extra data, numeric amount and false calendar date',()=>{
  expect(parseNativeNontradePlan(JSON.stringify({...root,events:[receipt]})).events).toHaveLength(1);
  expect(()=>parseNativeNontradePlan(JSON.stringify({...root,privateNote:'not allowed',events:[receipt]}))).toThrow();
  expect(()=>parseNativeNontradePlan(JSON.stringify({...root,events:[{...receipt,expected_total:1}]}))).toThrow();
  expect(()=>parseNativeNontradePlan(JSON.stringify({...root,events:[{...receipt,source_date:'2025-02-30'}]}))).toThrow();
 });
 it('keeps native receipts, explicit costs, divergence and unavailable fee evidence separate',()=>{
  const x=project([fact,cost]);expect(x.settlementFacts).toHaveLength(1);expect(x.explicitCosts).toHaveLength(2);expect(x.explicitCostsSar?.exact).toEqual({numerator:'13023',denominator:'100000'});
  expect(x.explicitCosts[0].linkedTradeId).toBe(cost.legacy_transaction_id);expect(x.notPortfolioRoi).toBe(true);
  expect(project([fact]).explicitFeesSar).toBeNull();
  const divergent=project([{...fact,source_receipt_sar:'3.75001',source_minus_legacy_reference_sar:'0.00001',quality:'source_receipt_divergence_review'}]);
  expect(divergent.divergentReceiptCount).toBe(1);expect(divergent.settlementFacts).toHaveLength(0);
 });
 it('rejects stale rows, duplicate identities and net-trade fee duplication',()=>{
  expect(project([fact,{...fact,row_freshness:'stale_requires_review'}]).validSourceCount).toBe(0);
  expect(project([{...cost,source_reported_trade_cash_sar:'99.86977'}]).explicitCosts).toHaveLength(0);
  expect(project([{...cost,vat_component_identity:cost.fee_component_identity}]).explicitCosts).toHaveLength(0);
  expect(project([{...fact,row_freshness:'stale_requires_review'}]).coverage).toBe('unavailable');
 });
});
