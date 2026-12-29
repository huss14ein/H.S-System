import type {RecurringTransaction} from '../types';
/** Ordinary recurring expenses are expectations, not financial transactions. Existing transfer templates remain separate. */
export const isExpectedOnlyRecurringExpense=(r:Pick<RecurringTransaction,'type'|'category'>)=>r.type==='expense'&&String(r.category).trim().toLowerCase()!=='transfer';
export const exactBillMinor=(value:string):string=>{
 if(!/^\d{1,10}(?:\.\d{1,2})?$/.test(value.trim()))throw Error('Enter an exact amount with at most two decimal places.');
 const [w,f='']=value.trim().split('.');const n=BigInt(w)*100n+BigInt(f.padEnd(2,'0'));if(n<=0n)throw Error('Positive amount required.');return n.toString();
};
export const billMinorDisplay=(v:string,currency:string)=>{if(!/^\d+$/.test(v))throw Error('Exact minor units required');const n=BigInt(v);return (n/100n).toLocaleString('en-US')+'.'+(n%100n).toString().padStart(2,'0')+' '+currency;};
export const currentRiyadhBillMonth=()=>new Intl.DateTimeFormat('en-CA',{timeZone:'Asia/Riyadh',year:'numeric',month:'2-digit'}).formatToParts(new Date()).filter(p=>p.type==='year'||p.type==='month').map(p=>p.value).join('-');
