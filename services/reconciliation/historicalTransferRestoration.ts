import type {Account,InvestmentPortfolio,InvestmentTransaction,ReconciliationAdjustmentRecord} from '../../types';
import {isPersonalWealth} from '../../utils/wealthScope';
import {appCalendarTodayYmd} from './constants';

type HistoricalTransferMarker={
 historicalTransferRestorationId?:string|null;
 historical_transfer_restoration_id?:string|null;
 note?:string|null;
};
export function isHistoricalTransferRestorationRow(t:HistoricalTransferMarker|undefined|null):boolean {
 if(!t)return false;
 return Boolean(t.historicalTransferRestorationId??t.historical_transfer_restoration_id)
    || String(t.note??'').startsWith('historical_statement: corroborated transfer')
    || String(t.note??'').startsWith('reconciliation:historical_transfer_basis:');
}
export function excludeBalancedHistoricalTransferPairs(txs:readonly InvestmentTransaction[]):InvestmentTransaction[]{
 const byId=new Map<string,InvestmentTransaction[]>();
 for(const t of txs){
   const key=t.historicalTransferRestorationId??(t as HistoricalTransferMarker).historical_transfer_restoration_id;
   if(!key)continue;
   const list=byId.get(key)??[];list.push(t);byId.set(key,list);
 }
 const skip=new Set<string>();
 for(const rows of byId.values()){
   if(rows.length!==2)continue;
   const principal=rows.find(t=>t.note?.startsWith('historical_statement: corroborated transfer'));
   const basis=rows.find(t=>t.note?.startsWith('reconciliation:historical_transfer_basis:'));
   if(!principal||!basis||!((principal.type==='deposit'&&basis.type==='withdrawal')||
     (principal.type==='withdrawal'&&basis.type==='deposit'))||principal.accountId!==basis.accountId
     ||principal.portfolioId!==basis.portfolioId||principal.currency!==basis.currency
     ||!['SAR','USD'].includes(String(principal.currency))||Number(principal.total)!==Number(basis.total)||!(Number(principal.total)>0)
     ||String(principal.date).slice(0,10)>String(basis.date).slice(0,10))continue;
   skip.add(principal.id);skip.add(basis.id);
 }
 return txs.filter(t=>!skip.has(t.id));
}
export function matchedTransferAnchors(accounts:readonly Account[],adjustments:readonly ReconciliationAdjustmentRecord[],today=appCalendarTodayYmd()){
 return accounts.filter(a=>isPersonalWealth(a)&&['Checking','Savings','Credit','Investment'].includes(a.type)).flatMap(account=>{
   const anchor=adjustments.filter(a=>a.entityType==='account'&&a.entityId===account.id&&a.mechanism==='reconcile_balance'
      &&['applied','noop'].includes(a.status)&&!a.reversedByAdjustmentId&&a.effectiveDate.slice(0,10)===today
      &&Number(a.actualValue)===Number(account.balance)).sort((a,b)=>String(b.createdAt??'').localeCompare(String(a.createdAt??'')))[0];
   return anchor?[{account,anchor}]:[];
 });
}
export type TransferAnchor=ReturnType<typeof matchedTransferAnchors>[number];
export function validateHistoricalTransferSelection(args:{
 debit:TransferAnchor|undefined;credit:TransferAnchor|undefined;debitDate:string;creditDate:string;debitHash:string;creditHash:string;
 amount:string;portfolio:InvestmentPortfolio|undefined;bothSourcesVerified:boolean;
}){
 const {debit,credit}=args;
 if(!args.bothSourcesVerified)throw Error('Both independent statements must identify the same transfer.');
 if(!debit||!credit||debit.account.id===credit.account.id)throw Error('Choose two distinct matched accounts.');
 const d=debit.account,c=credit.account;
 const bank=(a:Account)=>a.type==='Checking'||a.type==='Savings';
 if(!((bank(d)&&['Checking','Savings','Credit','Investment'].includes(c.type))||(d.type==='Investment'&&bank(c))))throw Error('Unsupported transfer route.');
 const currency=d.currency??'SAR';
 if(currency!==(c.currency??'SAR'))throw Error('Different-currency transfer requires a separate verified FX workflow.');
 const day=(x:string)=>/^\d{4}-\d{2}-\d{2}$/.test(x)&&Number.isFinite(Date.parse(x))&&new Date(x).toISOString().slice(0,10)===x;
 if(!day(args.debitDate)||!day(args.creditDate)||args.debitDate>debit.anchor.effectiveDate.slice(0,10)||args.creditDate>credit.anchor.effectiveDate.slice(0,10)
   ||Math.abs(Date.parse(args.debitDate)-Date.parse(args.creditDate))>7*86400000)throw Error('Invalid or incompatible statement posting dates.');
 if(!/^[0-9a-f]{64}$/.test(args.debitHash)||! /^[0-9a-f]{64}$/.test(args.creditHash)||args.debitHash===args.creditHash)throw Error('Supply two distinct verified source hashes.');
 const amount=Number(args.amount);
 if(!/^\d+(\.\d{1,2})?$/.test(args.amount.trim())||!(amount>0&&amount<=100000000))throw Error('Invalid principal amount.');
 const invest=d.type==='Investment'?d.id:c.type==='Investment'?c.id:null;
 if(invest&&(!args.portfolio||args.portfolio.accountId!==invest||!isPersonalWealth(args.portfolio)))throw Error('Choose the verified investment portfolio.');
 if(!invest&&args.portfolio)throw Error('Unexpected investment portfolio.');
 return {p_debit_account:d.id,p_credit_account:c.id,p_debit_anchor:debit.anchor.id,p_credit_anchor:credit.anchor.id,
 p_debit_balance:Number(d.balance),p_credit_balance:Number(c.balance),p_debit_date:args.debitDate,p_credit_date:args.creditDate,
 p_debit_source_hash:args.debitHash,p_credit_source_hash:args.creditHash,p_currency:currency,p_amount:amount,p_investment_portfolio:args.portfolio?.id??null};
}
