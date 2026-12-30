import {describe,it,expect} from 'vitest';
import {buildSubscriptionRenewals,parseSubscriptionMinor,nativeSubscriptionAmount} from '../services/subscriptionRenewals';
import type {SubscriptionRecord} from '../types';
const row=(id:string,currency:'SAR'|'USD',amount:number,date:string|undefined,cadence:SubscriptionRecord['cadence']='monthly',status:SubscriptionRecord['status']='active'):SubscriptionRecord=>({id,name:id,amount,currency,nextRenewalDate:date,cadence,status});
describe('subscription recorded next dates',()=>{
 it('does not invent recurring charges, excludes paused, keeps currencies native',()=>{
 const r=buildSubscriptionRenewals([row('a','SAR',12.31,'2027-01-01'),row('b','USD',2.02,'2027-01-02','yearly'),row('c','SAR',3,'2026-12-31','weekly'),row('d','SAR',8,undefined),row('e','SAR',10,'2027-01-01','monthly','paused')],'2027-01-01','2027-01-30')!;
 expect(r.totals).toEqual([['SAR',1231n],['USD',202n]]);expect(r.past).toHaveLength(1);expect(r.next).toHaveLength(2);expect(r.unknownDate).toBe(1);expect(r.nativeAnnual).toEqual([['SAR',39972n],['USD',202n]]);
 });
 it('rejects missing, fractional minor units and impossible dates',()=>{expect(parseSubscriptionMinor('1.001')).toBeNull();expect(parseSubscriptionMinor('0')).toBeNull();expect(nativeSubscriptionAmount(123n,'USD')).toBe('1.23 USD');expect(buildSubscriptionRenewals([], '2027-02-30','2027-03-02')).toBeNull();expect(buildSubscriptionRenewals([row('a','SAR',1,'2027-02-29')],'2027-02-01','2027-02-28')?.unknownDate).toBe(1);});
});
