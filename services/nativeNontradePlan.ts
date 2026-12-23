/** Strict sanitized reviewed plan parser. Raw statements, extra metadata, bank identities and JSON numbers are rejected. */
export type NativeNontradePlan={
 id:string;account_id:string;portfolio_id:string;anchor_id:string;expected_cash:string;source_start:string;source_end:string;source_statement_close:string;
 scope_kind:'explicit_reviewed_nontrade_event_window_not_statement_header';native_currency:'SAR';reference_fx:'3.75';manifest_hash:string;reviewed_preview_hash?:string;events:Record<string,string>[];
};
type Json=Record<string,unknown>;
const rec=(x:unknown):Json=>{if(!x||typeof x!=='object'||Array.isArray(x))throw Error('Reviewed source-only object required.');return x as Json;};
const str=(x:unknown):string=>typeof x==='string'?x:'';
const uuid=(s:string)=>/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(s);
const hex=(s:string)=>/^[a-f0-9]{64}$/.test(s);
const decimal=(s:string,signed=false)=>new RegExp('^'+(signed?'-?':'')+'[0-9]{1,18}(\\.[0-9]{1,18})?$').test(s);
const date=(s:string)=>/^\d{4}-\d{2}-\d{2}$/.test(s)&&Number.isFinite(Date.parse(s+'T00:00:00Z'))&&new Date(s+'T00:00:00Z').toISOString().slice(0,10)===s;
const time=(s:string)=>/^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}(\.\d{1,6})?(Z|[+-]\d{2}(:\d{2})?)$/.test(s)&&Number.isFinite(Date.parse(s));
function exactKeys(x:Json,required:readonly string[],optional:readonly string[]=[]){
 if(required.some(k=>!Object.prototype.hasOwnProperty.call(x,k))||Object.keys(x).some(k=>!required.includes(k)&&!optional.includes(k)))throw Error('Use sanitized source-only JSON fields; no extra metadata.');
}
const baseKeys=['kind','legacy_transaction_id','source_hash','symbol','source_date','expected_date','expected_total','expected_currency','expected_type','expected_updated_at','source_basis'];
const dividendKeys=['source_receipt_sar'];
const costKeys=['trade_cash_basis','trade_source_hash','source_quantity','source_price_sar','source_gross_sar','source_reported_trade_cash_sar','source_fee_sar','source_vat_sar','source_net_signed_sar'];
export function parseNativeNontradePlan(text:string):NativeNontradePlan{
 if(typeof text!=='string'||text.length>2_000_000)throw Error('Reviewed plan too large.');
 const p=rec(JSON.parse(text));
 exactKeys(p,['id','account_id','portfolio_id','anchor_id','expected_cash','source_start','source_end','source_statement_close','scope_kind','native_currency','reference_fx','manifest_hash','events'],['reviewed_preview_hash']);
 if(!['id','account_id','portfolio_id','anchor_id'].every(k=>uuid(str(p[k])))||!hex(str(p.manifest_hash))||(p.reviewed_preview_hash!==undefined&&!hex(str(p.reviewed_preview_hash)))||!decimal(str(p.expected_cash),true)||!decimal(str(p.source_statement_close),true)||p.scope_kind!=='explicit_reviewed_nontrade_event_window_not_statement_header'||p.native_currency!=='SAR'||p.reference_fx!=='3.75'||!date(str(p.source_start))||!date(str(p.source_end))||str(p.source_start)>str(p.source_end)||!Array.isArray(p.events)||!p.events.length||p.events.length>5000)throw Error('Invalid exact reviewed source scope.');
 const rows=new Set<string>(),hashes=new Set<string>();
 const events=p.events.map(v=>{
  const e=rec(v),kind=str(e.kind);
  exactKeys(e,[...baseKeys,...(kind==='dividend_receipt'?dividendKeys:kind==='trade_fee_vat'?costKeys:[])]);
  if(!Object.values(e).every(x=>typeof x==='string')||!uuid(str(e.legacy_transaction_id))||rows.has(str(e.legacy_transaction_id))||!hex(str(e.source_hash))||hashes.has(str(e.source_hash))||!(/^[A-Z0-9.\-]{1,20}$/).test(str(e.symbol))||!date(str(e.source_date))||!date(str(e.expected_date))||str(e.source_date)<str(p.source_start)||str(e.source_date)>str(p.source_end)||str(e.expected_date)>str(p.source_end)||!time(str(e.expected_updated_at))||!decimal(str(e.expected_total))||!['USD','SAR'].includes(str(e.expected_currency)))throw Error('Invalid or duplicated reviewed source row.');
  if(kind==='dividend_receipt'){
   if(e.expected_type!=='dividend'||e.source_basis!=='native_statement_receipt_not_gross_entitlement'||!decimal(str(e.source_receipt_sar)))throw Error('Native receipt evidence only; not gross entitlement.');
  }else if(kind==='trade_fee_vat'){
   if(!['buy','sell'].includes(str(e.expected_type))||e.source_basis!=='explicit_separate_fee_vat_statement_lines'||e.trade_cash_basis!=='gross_excludes_separate_fee_vat'||!hex(str(e.trade_source_hash))||e.trade_source_hash===e.source_hash||!costKeys.slice(2,-1).every(k=>decimal(str(e[k])))||!decimal(str(e.source_net_signed_sar),true))throw Error('Explicit separately stated gross trade fee/VAT source required.');
  }else throw Error('Unsupported event kind.');
  rows.add(str(e.legacy_transaction_id));hashes.add(str(e.source_hash));return e as Record<string,string>;
 });
 return {...p,events} as NativeNontradePlan;
}
export type NativeNontradeRevocation={batch_id:string;manifest_hash:string;account_id:string;portfolio_id:string;anchor_id:string;expected_cash:string;reason:string};
export function parseNativeNontradeRevocation(text:string):NativeNontradeRevocation{
 if(typeof text!=='string'||text.length>2_000_000)throw Error('Reviewed revocation too large.');
 const p=rec(JSON.parse(text));exactKeys(p,['batch_id','manifest_hash','account_id','portfolio_id','anchor_id','expected_cash','reason']);
 if(!['batch_id','account_id','portfolio_id','anchor_id'].every(k=>uuid(str(p[k])))||!hex(str(p.manifest_hash))||!decimal(str(p.expected_cash),true)||typeof p.reason!=='string'||p.reason.trim().length<12||p.reason.trim().length>500)throw Error('Exact reviewed revocation scope and reason required.');
 return p as NativeNontradeRevocation;
}
