import { decimalRational } from './exactVerifiedRealizedProjection';
const decimal=(v:unknown,signed=true):v is string=>typeof v==='string'&&(signed?/^-?\d{1,10}(\.\d{1,8})?$/:/^\d{1,10}(\.\d{1,8})?$/).test(v);
const hash=(v:unknown):v is string=>typeof v==='string'&&/^[a-f0-9]{64}$/.test(v);
const uuid=(v:unknown):v is string=>typeof v==='string'&&/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i.test(v);
type MarkPlan={id:string;account_id:string;portfolio_id:string;currency:'SAR'|'USD';as_of_date:string;exact_cutoff_at:string;market_value:string;total_cash:string;net_assets:string;buying_power:string|null;mark_source:'owner_confirmed'|'official_statement_verified';mark_hash:string;same_cutoff:true;exclusive_account:true;capital_unavailable:true};
const allowed=new Set(['id','account_id','portfolio_id','currency','as_of_date','exact_cutoff_at','market_value','total_cash','net_assets','buying_power','mark_source','mark_hash','same_cutoff','exclusive_account','capital_unavailable']);
export function parseVerifiedBrokerMarkOnly(raw:string):MarkPlan{
 const p=JSON.parse(raw) as Record<string,unknown>;
 if(!p||typeof p!=='object'||Array.isArray(p)||Object.keys(p).some(k=>!allowed.has(k))||!uuid(p.id)||!uuid(p.account_id)||!uuid(p.portfolio_id)||!['SAR','USD'].includes(String(p.currency))||!hash(p.mark_hash)||!['owner_confirmed','official_statement_verified'].includes(String(p.mark_source))||p.same_cutoff!==true||p.exclusive_account!==true||p.capital_unavailable!==true)throw Error('Sanitized exclusive mark only; capital unavailable.');
 if(!decimal(p.market_value,false)||!decimal(p.total_cash)||!decimal(p.net_assets)||!(p.buying_power===null||decimal(p.buying_power,false)))throw Error('Exact finite decimal strings required.');
 const a=decimalRational(p.market_value),b=decimalRational(p.total_cash),n=decimalRational(p.net_assets);
 if(!a||!b||!n||a.n*b.d*n.d+b.n*a.d*n.d!==n.n*a.d*b.d)throw Error('Market + cash must equal exact net assets.');
 if(typeof p.as_of_date!=='string'||!/^\d{4}-\d{2}-\d{2}$/.test(p.as_of_date)||typeof p.exact_cutoff_at!=='string'||!p.exact_cutoff_at.startsWith(p.as_of_date+'T')||!/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\+03:00$/.test(p.exact_cutoff_at)||!Number.isFinite(Date.parse(p.exact_cutoff_at)))throw Error('Exact Saudi cutoff required.');
 return p as MarkPlan;
}
export type VerifiedBrokerMarkOnlyPlan=MarkPlan;
