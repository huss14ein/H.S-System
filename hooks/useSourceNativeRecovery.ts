import { useEffect, useState } from 'react';
import { supabase } from '../services/supabaseClient';

export type SourceRecoveryRow={ordinal:number;date:string;settle_date:string|null;kind:string;label:string|null;amount_minor:string;quantity:string|null;running_minor:string};
export type SourceRecoveryContract={label:string;funded_minor:string;cancelled_minor:string;returned_minor:string;principal_minor:string;profit_minor:string;fee_minor:string;vat_minor:string};
export type SourceWalletCacheAudit={account_id:string;mapped_count:number;source_group_count:number;mapped_principal_minor:string;before_cash_minor:string;after_cash_minor:string;whole_account_closed:false};
export type SourceWalletRouteReview={account_id:string;reviewed_routes:number;external_routes:number;held_routes:number;issuer_receipts_minor:string;owner_book_funding_minor:string;owner_native_count?:number;owner_native_funding_minor?:string;whole_account_closed:false;route_evidence_only:true};
export type SourceWalletAuthority={account_id:string;status:'complete_source_wallet_economic_ledger'|'source_wallet_economic_authority_held_stale';cutoff?:string;native_rows?:number;source_contracts?:number;outstanding_contracts?:number;fully_returned_contracts?:number;cancelled_contracts?:number;cash_minor?:string;stored_cash_minor?:string;cash_drift_minor?:string;principal_minor?:string;realized_minor?:string;funding_minor?:string;carrying_minor?:string;projected_profit_minor?:string;funded_minor?:string;net_funded_contract_minor?:string;cancelled_minor?:string;returned_principal_minor?:string;gross_profit_minor?:string;fee_minor?:string;vat_minor?:string;all_receipts_minor?:string;active_receipts_minor?:string;reported_remaining_future_total_minor?:string;legacy_audited_count?:number;mapped_legal_contracts?:number;source_contracts_without_legal_mapping?:number;external_source_rows?:number;legacy_excluded_from_scoped_economics?:boolean;external_origins_not_household_capital?:boolean;legal_terms_held?:boolean;lifetime_market_roi_held?:boolean;no_additional_financial_posting?:boolean;contracts?:Array<{label:string;state:string;net_profit_minor:string;row_count:number}>};
export type SourceRecoveryReport={wallet_authority?:SourceWalletAuthority;wallet_route_review?:SourceWalletRouteReview;wallet_cache_audit?:SourceWalletCacheAudit;account_id:string;account_name:string;source_type:'wallet'|'broker';cutoff:string;valid:boolean;hold_reason:string;cash_minor:string|null;principal_minor:string|null;realized_minor:string|null;funding_minor:string|null;carrying_minor:string|null;posted_minor:string|null;pending_minor:string|null;conditional_book_minor:string|null;mark_minor:string|null;projected_profit_minor:string|null;rows:SourceRecoveryRow[];contracts:SourceRecoveryContract[];holdings:{symbol:string;quantity:string}[]};
const exactMinor=(value:unknown):value is string=>typeof value==='string'&&/^-?\d+$/.test(value);
export function exactSourceCarryingReturn(report:SourceRecoveryReport):{exact:string;display:string}|null{
 if(!report.valid||report.source_type!=='wallet'||![report.cash_minor,report.principal_minor,report.realized_minor,report.funding_minor,report.carrying_minor].every(exactMinor))return null;
 const cash=BigInt(report.cash_minor!),principal=BigInt(report.principal_minor!),realized=BigInt(report.realized_minor!),funding=BigInt(report.funding_minor!),carrying=BigInt(report.carrying_minor!);
 if(funding<=0n||cash<0n||principal<0n||cash+principal!==carrying||funding+realized!==carrying)return null;
 // Integer minor amounts cancel exactly in the ratio. Display-only rounding to two percentage decimals, half away from zero.
 const absolute=realized<0n?-realized:realized,scaled=absolute*10000n,whole=scaled/funding,remainder=scaled%funding,rounded=whole+(remainder*2n>=funding?1n:0n);
 return {exact:realized.toLocaleString('en-US')+' ÷ '+funding.toLocaleString('en-US')+' × 100%',display:(realized<0n&&rounded!==0n?'-':'')+(rounded/100n).toLocaleString('en-US')+'.'+String(rounded%100n).padStart(2,'0')+'%'};
}
type State={owner:string|null;reports:SourceRecoveryReport[];ready:boolean;error:boolean};
export function completeWalletAuthority(r:SourceRecoveryReport):SourceWalletAuthority|null{
 const a=r.wallet_authority;
 if(!r.valid||r.source_type!=='wallet'||!a||a.status!=='complete_source_wallet_economic_ledger'||a.account_id!==r.account_id||a.cutoff!==r.cutoff||a.cash_minor!==r.cash_minor||a.stored_cash_minor!==a.cash_minor||a.cash_drift_minor!=='0'||a.principal_minor!==r.principal_minor||a.realized_minor!==r.realized_minor||a.funding_minor!==r.funding_minor||a.carrying_minor!==r.carrying_minor||a.projected_profit_minor!==r.projected_profit_minor||a.native_rows!==r.rows.length||a.source_contracts!==r.contracts.length||a.contracts?.length!==a.source_contracts||a.legacy_excluded_from_scoped_economics!==true||a.external_origins_not_household_capital!==true||a.legal_terms_held!==true||a.lifetime_market_roi_held!==true||a.no_additional_financial_posting!==true)return null;
 if(![a.native_rows,a.source_contracts,a.outstanding_contracts,a.fully_returned_contracts,a.cancelled_contracts,a.legacy_audited_count,a.mapped_legal_contracts,a.source_contracts_without_legal_mapping,a.external_source_rows].every(v=>Number.isSafeInteger(v)&&Number(v)>=0)||(a.outstanding_contracts!+a.fully_returned_contracts!+a.cancelled_contracts!)!==a.source_contracts||(a.mapped_legal_contracts!+a.source_contracts_without_legal_mapping!)!==a.source_contracts)return null;
 const amounts=[a.cash_minor,a.principal_minor,a.realized_minor,a.funding_minor,a.carrying_minor,a.projected_profit_minor,a.funded_minor,a.net_funded_contract_minor,a.cancelled_minor,a.returned_principal_minor,a.gross_profit_minor,a.fee_minor,a.vat_minor,a.all_receipts_minor,a.active_receipts_minor,a.reported_remaining_future_total_minor];
 if(!amounts.every(exactMinor)||!amounts.filter((_,i)=>i!==2&&i!==3).every(x=>BigInt(x!)>=0n))return null;
 if(BigInt(a.funded_minor!)-BigInt(a.cancelled_minor!)!==BigInt(a.net_funded_contract_minor!)||BigInt(a.net_funded_contract_minor!)-BigInt(a.returned_principal_minor!)!==BigInt(a.principal_minor!)||BigInt(a.gross_profit_minor!)-BigInt(a.fee_minor!)-BigInt(a.vat_minor!)!==BigInt(a.realized_minor!))return null;
 if(BigInt(a.principal_minor!)+BigInt(a.cash_minor!)!==BigInt(a.carrying_minor!)||BigInt(a.funding_minor!)+BigInt(a.realized_minor!)!==BigInt(a.carrying_minor!)||BigInt(a.returned_principal_minor!)+BigInt(a.realized_minor!)!==BigInt(a.all_receipts_minor!)||BigInt(a.principal_minor!)+BigInt(a.projected_profit_minor!)!==BigInt(a.reported_remaining_future_total_minor!))return null;
 return a;
}
export const sourceRecoveryHeld=(state:State)=>!state.ready||state.error||state.reports.length>0;
export function useSourceNativeRecovery(owner:string|null|undefined):State{
 const [state,setState]=useState<State>({owner:null,reports:[],ready:false,error:false});
 useEffect(()=>{
  let disposed=false;setState({owner:owner??null,reports:[],ready:false,error:false});
  if (!owner||!supabase)return;
  void Promise.all([Promise.resolve(supabase.rpc('read_source_native_recovery')),Promise.resolve(supabase.rpc('read_source_wallet_cache_audit')),Promise.resolve(supabase.rpc('read_source_wallet_route_reviews')),Promise.resolve(supabase.rpc('read_my_complete_source_wallet_ledger'))]).then(([{data,error},audit,routes,authority])=>{
   const audits:Array<SourceWalletCacheAudit>=!audit.error&&Array.isArray(audit.data)?audit.data:[];
   const relations:Array<SourceWalletRouteReview>=!routes.error&&Array.isArray(routes.data)?routes.data:[];
   const authorities:Array<SourceWalletAuthority>=!authority.error&&Array.isArray(authority.data)?authority.data:[];
   const reports:SourceRecoveryReport[]=!error&&Array.isArray(data)?data.map((r:SourceRecoveryReport)=>({...r,wallet_cache_audit:audits.find(a=>a.account_id===r.account_id),wallet_route_review:relations.find(a=>a.account_id===r.account_id),wallet_authority:authorities.find(a=>a.account_id===r.account_id)})):[];
   if(!disposed)setState({owner,reports,ready:true,error:!!error||!Array.isArray(data)||!!audit.error||!Array.isArray(audit.data)||!!routes.error||!Array.isArray(routes.data)||!!authority.error||!Array.isArray(authority.data)});
  }).catch(()=>{if(!disposed)setState({owner,reports:[],ready:true,error:true})});
  return ()=>{disposed=true};
 },[owner]);
 return state.owner===owner?state:{owner:owner??null,reports:[],ready:false,error:false};
}
export function formatSourceMinor(minor:unknown):string{
 if(!exactMinor(minor))return 'N/A';
 const v=BigInt(minor),abs=v<0n?-v:v;
 return (v<0n?'-':'')+'SAR '+(abs/100n).toLocaleString('en-US')+'.'+(abs%100n).toString().padStart(2,'0');
}
