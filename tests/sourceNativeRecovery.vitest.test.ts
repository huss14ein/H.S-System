import {describe,it,expect} from 'vitest';
import {formatSourceMinor,sourceRecoveryHeld,completeWalletAuthority,exactSourceCarryingReturn} from '../hooks/useSourceNativeRecovery';
describe('source recovery exact display and fail-closed routing',()=>{
 it('retains all integer minor digits without Number rounding',()=>{
  expect(formatSourceMinor('900719925474099301')).toBe('SAR 9,007,199,254,740,993.01');
  expect(formatSourceMinor('-1')).toBe('-SAR 0.01');expect(formatSourceMinor('0')).toBe('SAR 0.00');
  expect(formatSourceMinor('1.1')).toBe('N/A');expect(formatSourceMinor(null)).toBe('N/A');expect(formatSourceMinor(900719925474099301)).toBe('N/A');expect(formatSourceMinor(undefined)).toBe('N/A');
 });
 it('calculates exact source-only rational and display-rounded percent, never a Number',()=>{
  const report:any={valid:true,source_type:'wallet',cash_minor:'1',principal_minor:'6',realized_minor:'1',funding_minor:'6',carrying_minor:'7',projected_profit_minor:'999999999'};
  expect(exactSourceCarryingReturn(report)).toEqual({exact:'1 ÷ 6 × 100%',display:'16.67%'});
  expect(exactSourceCarryingReturn({...report,principal_minor:'4',realized_minor:'-1',carrying_minor:'5'})).toEqual({exact:'-1 ÷ 6 × 100%',display:'-16.67%'});
  expect(exactSourceCarryingReturn({...report,cash_minor:'0',principal_minor:'19999',funding_minor:'20000',realized_minor:'-1',carrying_minor:'19999'})).toEqual({exact:'-1 ÷ 20,000 × 100%',display:'-0.01%'});
  expect(exactSourceCarryingReturn({...report,cash_minor:'0',principal_minor:'900719925474099302',funding_minor:'900719925474099301',realized_minor:'1',carrying_minor:'900719925474099302'})).toEqual({exact:'1 ÷ 900,719,925,474,099,301 × 100%',display:'0.00%'});
  for(const mutation of [{funding_minor:'0'},{realized_minor:null},{cash_minor:1},{carrying_minor:'8'},{source_type:'broker'},{valid:false}])expect(exactSourceCarryingReturn({...report,...mutation})).toBeNull();
 });
 it('holds unknown, error and source reviews instead of publishing stale aggregate',()=>{
  expect(sourceRecoveryHeld({owner:'u',reports:[],ready:false,error:false})).toBe(true);
  expect(sourceRecoveryHeld({owner:'u',reports:[],ready:true,error:true})).toBe(true);
  expect(sourceRecoveryHeld({owner:'u',reports:[{} as any],ready:true,error:false})).toBe(true);
  expect(sourceRecoveryHeld({owner:'u',reports:[],ready:true,error:false})).toBe(false);
 });
 it('certifies only exact coherent complete account authority without unlocking consolidated totals',()=>{
  const base:any={account_id:'synthetic',source_type:'wallet',cutoff:'2026-01-01',valid:true,cash_minor:'100',principal_minor:'200',realized_minor:'40',funding_minor:'260',carrying_minor:'300',projected_profit_minor:'20',rows:[{}],contracts:[{}]};
  const auth:any={account_id:'synthetic',status:'complete_source_wallet_economic_ledger',cutoff:'2026-01-01',native_rows:1,source_contracts:1,outstanding_contracts:1,fully_returned_contracts:0,cancelled_contracts:0,cash_minor:'100',stored_cash_minor:'100',cash_drift_minor:'0',principal_minor:'200',realized_minor:'40',funding_minor:'260',carrying_minor:'300',projected_profit_minor:'20',funded_minor:'200',net_funded_contract_minor:'200',cancelled_minor:'0',returned_principal_minor:'0',gross_profit_minor:'40',fee_minor:'0',vat_minor:'0',all_receipts_minor:'40',active_receipts_minor:'40',reported_remaining_future_total_minor:'220',legacy_audited_count:2,mapped_legal_contracts:1,source_contracts_without_legal_mapping:0,external_source_rows:1,legacy_excluded_from_scoped_economics:true,external_origins_not_household_capital:true,legal_terms_held:true,lifetime_market_roi_held:true,no_additional_financial_posting:true,contracts:[{}]};
  const report={...base,wallet_authority:auth};expect(completeWalletAuthority(report)).toBe(auth);expect(sourceRecoveryHeld({owner:'u',ready:true,error:false,reports:[report]})).toBe(true);
  for(const bad of [{...auth,status:'source_wallet_economic_authority_held_stale'},{...auth,cash_drift_minor:'1'},{...auth,source_contracts:2},{...auth,legacy_excluded_from_scoped_economics:false},{...auth,reported_remaining_future_total_minor:'221'},{...auth,gross_profit_minor:'45'},{...auth,funded_minor:'201'},{...auth,net_funded_contract_minor:'201'}])expect(completeWalletAuthority({...base,wallet_authority:bad})).toBeNull();
 });
});
