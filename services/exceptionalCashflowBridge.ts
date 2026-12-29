/** Actual-date account movements only. Recovery memos, noncash offsets and inferred receivables are never inputs. */
import {bookedMinorUnits} from './transactionBudgetAllocations';
import {THIRD_PARTY_OUTLAY,THIRD_PARTY_RECEIPT} from './thirdParty/reimbursements';
import {VERIFIED_MERCHANT_REFUND,type OriginalRefundAttribution} from './originalRefundAttribution';
import {EXCEPTIONAL_PRINCIPAL,EXCEPTIONAL_CANCELLED_PAYMENT,OWNER_REIMBURSEMENT_ORIGINAL_BILL_UNMATCHED} from './transactionFilters';
export type NativeEffect='cash_account'|'card_liability';
export type ExceptionalCashKind='merchant_refund'|'third_party_outlay'|'third_party_receipt'|'unmatched_reimbursement'|'refundable_principal'|'cancelled_payment'|'receipt_attribution_held';
type NativeCurrency='SAR'|'USD';
export type CashBridgeTransaction={id:string;user_id?:string;date:string;accountId:string;category:string;type:string;amount:number;status?:string};
export type CashBridgeAccount={id:string;user_id?:string;owner?:string|null;type:string;currency?:string};
export type CashBridgeLine={currency:NativeCurrency;effect:NativeEffect;kind:ExceptionalCashKind;debits:string;credits:string;net:string;count:number};
export type ExceptionalCashflowBridge={scope:'approved owner account movements only';start:string;end:string;lines:CashBridgeLine[];held:number;excluded:number;complete:boolean};
const key=(s:unknown)=>String(s??'').trim().toLowerCase();
const asKind=(category:string):ExceptionalCashKind|null=>({[key(VERIFIED_MERCHANT_REFUND)]:'merchant_refund',[key(THIRD_PARTY_OUTLAY)]:'third_party_outlay',[key(THIRD_PARTY_RECEIPT)]:'third_party_receipt',[key(OWNER_REIMBURSEMENT_ORIGINAL_BILL_UNMATCHED)]:'unmatched_reimbursement',[key(EXCEPTIONAL_PRINCIPAL)]:'refundable_principal',[key(EXCEPTIONAL_CANCELLED_PAYMENT)]:'cancelled_payment'} as Record<string,ExceptionalCashKind>)[key(category)]??null;
const signedAmount=(n:bigint)=>`${n<0n?'-':''}${(n<0n?-n:n)/100n}.${String((n<0n?-n:n)%100n).padStart(2,'0')}`;
const personal=(a:CashBridgeAccount)=>['','null','undefined'].includes(key(a.owner));
const validDate=(s:string)=>/^\d{4}-\d{2}-\d{2}$/.test(s)&&Number.isFinite(Date.parse(s+'T00:00:00Z'))&&new Date(s+'T00:00:00Z').toISOString().slice(0,10)===s;
/** Caller must provide authenticated owner scope. Shared/managed rows are excluded, not attributed to owner. */
export function buildExceptionalCashflowBridge(txs:readonly CashBridgeTransaction[],accounts:readonly CashBridgeAccount[],ownerId:string|null|undefined,start:string,end:string,refundFacts?:readonly OriginalRefundAttribution[]|null):ExceptionalCashflowBridge {
 const result:ExceptionalCashflowBridge={scope:'approved owner account movements only',start,end,lines:[],held:0,excluded:0,complete:false};
 if(!ownerId||!validDate(start)||!validDate(end)||start>end)return result;
 const byAccount=new Map(accounts.map(a=>[a.id,a])),groups=new Map<string,{currency:NativeCurrency;effect:NativeEffect;kind:ExceptionalCashKind;debits:bigint;credits:bigint;count:number}>(),counts=new Map<string,number>();
 const facts=new Map<string,OriginalRefundAttribution[]>();for(const f of refundFacts??[]){const items=facts.get(f.receipt_id)??[];items.push(f);facts.set(f.receipt_id,items);}
 for(const t of txs)counts.set(t.id,(counts.get(t.id)??0)+1);
 for(const t of txs){const linked=facts.get(t.id)??[],recognized=asKind(t.category);const kind=recognized??(linked.length?'receipt_attribution_held':null);if(!kind)continue;const a=byAccount.get(t.accountId),date=String(t.date).slice(0,10);if(a&&(!personal(a)||(a.user_id&&a.user_id!==ownerId))||t.user_id&&t.user_id!==ownerId){result.excluded++;continue;}if(!validDate(date)){result.held++;continue;}if(date<start||date>end)continue;if(key(t.status)==='rejected'){result.excluded++;continue;}
  // Missing identity, ambiguous duplicate, unapproved source, unsupported currency or direction are held, never guessed.
  if(!a||a.user_id!==ownerId||t.user_id!==ownerId||!t.id||counts.get(t.id)!==1||key(t.status)!=='approved'){result.held++;continue;}
  const currency=a.currency==='SAR'||a.currency==='USD'?a.currency:null,effect=a.type==='Credit'?'card_liability':['Checking','Savings','Cash'].includes(a.type)?'cash_account':null,n=bookedMinorUnits(t.amount);
  if(!currency||!effect||n==null){result.held++;continue;}const minor=BigInt(n),debit=minor<0n;
  // A reversed attribution does not reverse the actual account receipt. Retain exact ledger movement independently as held-purpose credit only when every immutable historical receipt fact agrees. Stale or conflicting source stays held without a number.
  if(linked.length&&(kind!=='merchant_refund'&&kind!=='receipt_attribution_held'||linked.some(f=>f.status==='stale'||f.receipt_date!==date||f.currency!==currency||f.receipt_minor!==minor.toString()||kind==='receipt_attribution_held'&&f.status==='applied'))){result.held++;continue;}
  if(kind==='receipt_attribution_held'&&debit){result.held++;continue;}
 if(!minor||debit!==(t.type==='expense')||(!debit&&t.type!=='income')||(kind==='merchant_refund'||kind==='third_party_receipt'||kind==='unmatched_reimbursement')&&debit||kind==='third_party_outlay'&&!debit){result.held++;continue;}
  const groupKey=currency+'|'+effect+'|'+kind,g=groups.get(groupKey)??{currency,effect,kind,debits:0n,credits:0n,count:0};if(debit)g.debits-=minor;else g.credits+=minor;g.count++;groups.set(groupKey,g);
 }
 result.lines=[...groups.values()].map(g=>({currency:g.currency,effect:g.effect,kind:g.kind,debits:signedAmount(g.debits),credits:signedAmount(g.credits),net:signedAmount(g.credits-g.debits),count:g.count})).sort((a,b)=>(a.currency+'|'+a.effect+'|'+a.kind).localeCompare(b.currency+'|'+b.effect+'|'+b.kind));result.complete=result.held===0;return result;
}
export const exceptionalCashKindLabel:Record<ExceptionalCashKind,string>={merchant_refund:'Merchant refund',third_party_outlay:'Paid on behalf of another',third_party_receipt:'Third-party reimbursement',unmatched_reimbursement:'Reimbursement / original bill unmatched',refundable_principal:'Refundable principal',cancelled_payment:'Cancelled payment / reversal',receipt_attribution_held:'Recorded receipt / original attribution held or reversed'};
