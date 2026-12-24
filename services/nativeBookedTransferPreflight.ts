import type { Account } from '../types';
import { exactMinorUnits, minorUnitsToExactAmount, parseExactBookedCashInput } from '../utils/exactBookedCash';
export const settlementRequiredMessage='Actual cross-currency settlement evidence is required (source amount, destination amount and fee). Reference FX is not a posting rate. Transfer not recorded.';
export const unknownNativeCurrencyMessage='Native account currency is unavailable. Verify source and destination currencies before recording.';
export function bookedTransferCurrencyError(from:Pick<Account,'currency'>|undefined,to:Pick<Account,'currency'>|undefined):string|null {
  if(!from||!to||(from.currency!=='SAR'&&from.currency!=='USD')||(to.currency!=='SAR'&&to.currency!=='USD'))return unknownNativeCurrencyMessage;
  if(from.currency!==to.currency)return settlementRequiredMessage;
  return null;
}
/** Only exact booked-cent native transfer amounts. No FX source proof = no conversion. */
export function prepareNativeBookedTransfer(args:{from:Pick<Account,'id'|'currency'>|undefined;to:Pick<Account,'id'|'currency'>|undefined;amount:number|string;fee?:number|string;available?:number}):{ok:true;amount:number;fee:number;totalDebit:number;currency:'SAR'|'USD';amountMinor:bigint;feeMinor:bigint}|{ok:false;error:string} {
  if(!args.from||!args.to||args.from.id===args.to.id)return {ok:false,error:'Distinct source and destination accounts required.'};
  const currencyError=bookedTransferCurrencyError(args.from,args.to);if(currencyError)return {ok:false,error:currencyError};
  const read=(value:number|string)=>{if(typeof value==='string')return parseExactBookedCashInput(value);const minor=exactMinorUnits(value);return minor===null?null:minorUnitsToExactAmount(minor);};
  const amount=read(args.amount),fee=read(args.fee??0);
  if(amount==null||amount<=0||fee==null||fee<0)return {ok:false,error:'Enter a positive booked amount and nonnegative fee in exact native currency cents. Sub-cent source evidence requires separate review.'};
  const amountMinor=exactMinorUnits(amount)!,feeMinor=exactMinorUnits(fee)!,totalMinor=amountMinor+feeMinor;
  const totalDebit=minorUnitsToExactAmount(totalMinor);
  if(totalDebit===null)return {ok:false,error:'Exact combined debit cannot be represented safely.'};
  if(args.available!==undefined){const available=exactMinorUnits(args.available);if(available===null)return {ok:false,error:'Native available balance is not verified to booked cents.'};if(available<totalMinor)return {ok:false,error:'Insufficient native balance for the exact principal and fee.'};}
  return {ok:true,amount,fee,totalDebit,currency:args.from.currency!,amountMinor,feeMinor};
}
