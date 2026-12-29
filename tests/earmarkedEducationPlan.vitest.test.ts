import {describe,it,expect} from 'vitest';
import {reviewEarmarkedCommitments,type EarmarkedAssetView,type EarmarkedAllocation} from '../services/earmarkedCommitmentFunding';
import {reviewEducationReimbursement,projectEducationServicePeriod} from '../services/educationReimbursementReview';
describe('Earmarked commitment and reimbursement projections',()=>{
 const date='2027-05-28';
 const needs=[{id:'rent',requiredMinor:900000,readyBy:'2027-07-01'},{id:'fees',requiredMinor:1970000,readyBy:'2027-06-01'}];
 const assets:EarmarkedAssetView[]=[{assetId:'cash',basis:'cash',observedMinor:2000000,spendableMinor:1800000,observedOn:date},{assetId:'portfolio',basis:'investment',observedMinor:800000,spendableMinor:0,observedOn:date}];
 const allocations:EarmarkedAllocation[]=[{id:'a',commitmentId:'rent',assetId:'portfolio',principalMinor:900000,currentMinor:800000,cashAvailableMinor:0,asOf:date,sourceId:'x'},{id:'b',commitmentId:'fees',assetId:'cash',principalMinor:1800000,currentMinor:1800000,cashAvailableMinor:1800000,asOf:date,sourceId:'y'}];
 it('tracks investment loss but cannot turn it into spendable cash or new wealth',()=>{
  const p=reviewEarmarkedCommitments(needs,assets,allocations,date);
  expect(p[0]).toMatchObject({gainOrLossMinor:-100000,confirmedCashMinor:0,cashFundingGapMinor:900000,newAssetMinor:0,newExpenseMinor:0});
  expect(p[1]).toMatchObject({confirmedCashMinor:1800000,cashFundingGapMinor:170000,needsLiquidityReview:true});
 });
 it('rejects shared asset over-allocation; stale or absent evidence is held',()=>{
  expect(()=>reviewEarmarkedCommitments(needs,assets,[...allocations,{...allocations[1],id:'c',sourceId:'z',commitmentId:'rent'}],date)).toThrow(/more than once/);
  expect(reviewEarmarkedCommitments(needs,assets,allocations,'2027-05-29')[0].confirmedCashMinor).toBeNull();
  expect(reviewEarmarkedCommitments(needs,assets,[],date)[0].cashFundingGapMinor).toBeNull();
 });
 const invoices=[{id:'invoice',sourceId:'issuer-debit',postedOn:'2027-01-01',paidMinor:500000,eligibleMinor:500000}];
 const receipt={id:'credit',sourceId:'issuer-credit',postedOn:'2027-02-02',receivedMinor:600000,allocations:[{invoiceId:'invoice',minor:500000,proofId:'employer-statement-line'}],confirmedExcessMinor:100000,excessProofId:'employer-confirmed-allowance'};
 it('keeps original outlay, reimbursement and verified excess separate without a duplicate posting',()=>{
  expect(reviewEducationReimbursement(invoices,[receipt])).toMatchObject({paidMinor:500000,receivedMinor:600000,matchedMinor:500000,pendingMinor:0,confirmedExcessAllowanceMinor:100000,unallocatedReceiptMinor:0,earnedIncomeFromMatchedMinor:0,newFinancialPostings:0});
  expect(reviewEducationReimbursement(invoices,[{...receipt,confirmedExcessMinor:null}])).toMatchObject({confirmedExcessAllowanceMinor:0,unallocatedReceiptMinor:100000});
  expect(()=>reviewEducationReimbursement(invoices,[{...receipt,excessProofId:undefined}])).toThrow(/independent evidence/);
  expect(()=>reviewEducationReimbursement(invoices,[receipt,receipt])).toThrow(/Duplicate/);
 });
 it('partial receipts preserve pending amount; unmatched receipt cannot be assigned by amount',()=>{
  expect(reviewEducationReimbursement(invoices,[{...receipt,receivedMinor:200000,allocations:[{invoiceId:'invoice',minor:200000,proofId:'part'}],confirmedExcessMinor:null}]).pendingMinor).toBe(300000);
  expect(reviewEducationReimbursement(invoices,[{...receipt,allocations:[],confirmedExcessMinor:null}])).toMatchObject({pendingMinor:500000,unallocatedReceiptMinor:600000});
 });
 it('allocates advance payment to the next service cycle without changing original cash or duplicating the expense',()=>{
  const early=[{id:'advance',sourceId:'original-payment',postedOn:'2026-12-26',paidMinor:80000,eligibleMinor:80000,servicePeriodStart:'2026-12-28',servicePeriodEnd:'2027-01-27',servicePeriodProofId:'owner-service-proof'}];
  expect(reviewEducationReimbursement(early,[])).toMatchObject({paidMinor:80000,netCashOutflowMinor:80000,pendingMinor:80000,newFinancialPostings:0});
  expect(projectEducationServicePeriod(early,'2026-11-28','2026-12-27').allocatedServiceMinor).toBe(0);
  expect(projectEducationServicePeriod(early,'2026-12-28','2027-01-27')).toMatchObject({allocatedServiceMinor:80000,overlappingUnallocatedMinor:0,newCashPosting:false});
  expect(projectEducationServicePeriod(early,'2026-12-28','2027-12-27').allocatedServiceMinor).toBe(80000);
  expect(projectEducationServicePeriod(early,'2027-01-01','2027-01-31')).toMatchObject({allocatedServiceMinor:0,overlappingUnallocatedMinor:80000});
  expect(()=>reviewEducationReimbursement([{...early[0],servicePeriodProofId:null}],[])).toThrow(/service period evidence/);
 });

});
