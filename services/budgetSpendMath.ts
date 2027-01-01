import {projectBudgetPeriodTransactions} from './budgetPeriodAttribution';
import {projectRetirementMixedBudget} from './retirementMixedBudget';
import {projectOriginalRefundBudgets} from './originalRefundAttribution';
import type { FinancialData, Transaction } from '../types';
import { getSarPerUsdForCalendarDay } from './fxDailySeries';
import Decimal from 'decimal.js';
import { calendarDayStartMs } from '../utils/financialMonth';
import { countsAsExpenseForCashflowKpi } from './transactionFilters';
import { bookedMinorUnits, resolveTransactionBudgetAllocationEvidence } from './transactionBudgetAllocations';

/** Inclusive calendar-day range check (avoids UTC shift on `YYYY-MM-DD` strings). */
export function transactionDateInSpendWindow(
  dateInput: string | Date | undefined,
  rangeStart: Date,
  rangeEnd: Date,
): boolean {
  const ms = calendarDayStartMs(dateInput ?? '');
  if (!Number.isFinite(ms)) return false;
  return ms >= rangeStart.getTime() && ms <= rangeEnd.getTime();
}

/** Round a booked native amount to SAR minor units once; preserve native cents. */
export function bookedAmountToSarMinor(nativeMinor:number,currency:'SAR'|'USD',rate:number):number|null{
 if(!Number.isSafeInteger(nativeMinor)||currency==='USD'&&(!Number.isFinite(rate)||rate<=0))return null;
 const n=new Decimal(nativeMinor).times(currency==='USD'?String(rate):'1').toDecimalPlaces(0,Decimal.ROUND_HALF_UP).toNumber();
 return Number.isSafeInteger(n)?n:null;
}
type CurrencyInput={currency?:string;accountId?:string;account_id?:string;date?:string;amount?:number};
function resolveCurrency(tx:CurrencyInput,accounts:Map<string,'SAR'|'USD'>){
 const account=accounts.get(String(tx.accountId??tx.account_id??''));
 const explicit=tx.currency;
 const valid=explicit==='SAR'||explicit==='USD';
 return {currency:(valid?explicit:account??'SAR') as 'SAR'|'USD',complete:Boolean(account||valid)&&(!explicit||valid)&&(!explicit||!account||explicit===account),conflict:Boolean(explicit&&(!valid||account&&account!==explicit))};
}
export function expenseAmountSarForBudget(tx:CurrencyInput,accountCurrencyById:Map<string,'SAR'|'USD'>,data:FinancialData|null|undefined,uiExchangeRate:number):number{
 const amount=bookedMinorUnits(tx.amount);
 if(amount==null)return 0;
 const {currency}=resolveCurrency(tx,accountCurrencyById);
 const day=String(tx.date??'').slice(0,10),rate=day.length===10&&data?getSarPerUsdForCalendarDay(day,data,uiExchangeRate):uiExchangeRate;
 return (bookedAmountToSarMinor(Math.abs(amount),currency,rate)??0)/100;
}
export type BudgetSpendEvidence={spending:Map<string,number>;bookedTotalSar:number;allocatedTotalSar:number;residualSar:number;issueCount:number;complete:boolean};
export function aggregatePersonalBudgetSpendEvidenceSar(transactions:Transaction[],rangeStart:Date,rangeEnd:Date,accounts:Map<string,'SAR'|'USD'>,data:FinancialData|null|undefined,_uiExchangeRate:number):BudgetSpendEvidence{
 const cents=new Map<string,number>();let booked=0,allocated=0,issueCount=0;
 const refundProjection=projectOriginalRefundBudgets(transactions??[],data);
 const retirementProjection=projectRetirementMixedBudget(refundProjection.transactions,data);
 if(!refundProjection.complete||!retirementProjection.complete)return {spending:new Map(),bookedTotalSar:0,allocatedTotalSar:0,residualSar:0,issueCount:1,complete:false};
 const periodProjection=projectBudgetPeriodTransactions(retirementProjection.transactions,data);
 if(!periodProjection.complete)return {spending:new Map(),bookedTotalSar:0,allocatedTotalSar:0,residualSar:0,issueCount:1,complete:false};
 for(const t of periodProjection.transactions){
  if(!countsAsExpenseForCashflowKpi(t)||(t.status??'Approved')!=='Approved'||!transactionDateInSpendWindow(t.date,rangeStart,rangeEnd))continue;
  const {currency,complete,conflict}=resolveCurrency(t,accounts);
  const evidence=resolveTransactionBudgetAllocationEvidence(t,currency);
  // A displayed/forward-filled daily reference is not the issuer's native settled SAR amount.
  // Ordinary USD budget rows currently lack an independently reviewed transaction FX receipt.
  // Keep those rows visible in the native ledger and hold the SAR decision rather than inventing a conversion.
  if(!complete||conflict||currency!=='SAR'){issueCount++;continue;}
  const rate=1;
  const parent=evidence.parentMinor==null?null:bookedAmountToSarMinor(evidence.parentMinor,currency,rate);
  if(parent==null||conflict){issueCount++;continue;}
  let lineSum=0;
  for(const line of evidence.allocations){const n=bookedAmountToSarMinor(bookedMinorUnits(line.amount)!,currency,rate);if(n==null)continue;lineSum+=n;cents.set(line.category,(cents.get(line.category)??0)+n);}
  if(!Number.isSafeInteger(booked+parent)||!Number.isSafeInteger(allocated+lineSum)){throw new Error('Budget amount exceeds safe minor-unit range.');}
  booked+=parent;allocated+=lineSum;
  if(!complete||!evidence.complete||lineSum!==parent)issueCount++;
 }
 return {spending:new Map([...cents].map(([k,v])=>[k,v/100])),bookedTotalSar:booked/100,allocatedTotalSar:allocated/100,residualSar:(booked-allocated)/100,issueCount,complete:issueCount===0};
}
export function aggregatePersonalBudgetCategorySpendSar(transactions:Transaction[],rangeStart:Date,rangeEnd:Date,accounts:Map<string,'SAR'|'USD'>,data:FinancialData|null|undefined,uiExchangeRate:number):Map<string,number>{
 return aggregatePersonalBudgetSpendEvidenceSar(transactions,rangeStart,rangeEnd,accounts,data,uiExchangeRate).spending;
}
