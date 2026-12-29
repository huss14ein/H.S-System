/** Exact reviewed card exposure source basis, not a cash transaction or a claim that
 * pending authorizations are posted. The separately observed neutral difference
 * is disclosed without inventing expense, income, payment, or fee. */
export interface CompleteCardEconomicSource {
 account_id:string;status:'complete_source_card_economic_ledger';opening_minor:number;
 approved_ledger_net_minor:number;unclassified_observed_difference_minor:number;current_balance_minor:number;utilized_minor:number;
 excluded_observation_ids?:string[];issuer_rows:number;canonical_groups:number;peer_payment_groups:number;issuer_cutoff:string;owner_cutoff:string;
 peer_current_balances_changed:false;neutral_observation_is_transaction:false;no_cash_plug:true;
}
const verifiedCardSources=new WeakSet<object>();
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const ymd=/^\d{4}-\d{2}-\d{2}$/;
export function parseCompleteCardEconomicSources(raw:unknown):CompleteCardEconomicSource[]{
 if(!Array.isArray(raw))return [];
 const rows=raw.filter((r):r is CompleteCardEconomicSource=>r&&typeof r==='object'&&typeof r.account_id==='string'&&uuid.test(r.account_id)&&r.status==='complete_source_card_economic_ledger'&&r.no_cash_plug===true&&r.peer_current_balances_changed===false&&r.neutral_observation_is_transaction===false&&[r.opening_minor,r.approved_ledger_net_minor,r.unclassified_observed_difference_minor,r.current_balance_minor,r.utilized_minor,r.issuer_rows,r.canonical_groups,r.peer_payment_groups].every(Number.isSafeInteger)&&r.opening_minor>=0&&r.unclassified_observed_difference_minor>=0&&r.utilized_minor>=0&&r.issuer_rows>0&&(r.excluded_observation_ids===undefined||(Array.isArray(r.excluded_observation_ids)&&r.excluded_observation_ids.every((id:unknown)=>typeof id==='string'&&uuid.test(id))&&new Set(r.excluded_observation_ids).size===r.excluded_observation_ids.length))&&r.canonical_groups>0&&r.peer_payment_groups>=0&&r.peer_payment_groups<=r.canonical_groups&&r.current_balance_minor===-r.utilized_minor&&typeof r.issuer_cutoff==='string'&&typeof r.owner_cutoff==='string'&&ymd.test(r.issuer_cutoff)&&ymd.test(r.owner_cutoff)&&r.issuer_cutoff<=r.owner_cutoff&&(-BigInt(r.opening_minor)+BigInt(r.approved_ledger_net_minor)-BigInt(r.unclassified_observed_difference_minor))===BigInt(r.current_balance_minor));
 return rows.filter(r=>raw.filter(x=>x?.account_id===r.account_id).length===1).map(r=>{const v={...r};verifiedCardSources.add(v);return v;});
}
export function isVerifiedCompleteCardEconomicSource(r:unknown):r is CompleteCardEconomicSource{return !!r&&typeof r==='object'&&verifiedCardSources.has(r as object);}
