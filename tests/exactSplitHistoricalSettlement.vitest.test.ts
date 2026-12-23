import {describe,it,expect} from 'vitest';
import {projectGroupedHistoricalSettlement,type SplitScope} from '../services/exactGroupedHistoricalSettlement';
import type {InvestmentTransaction} from '../types';
import type {VerifiedTradeSettlementScope} from '../services/exactHistoricalSettlement';
const a='acct',p='portfolio',source='source',legacy='legacy',hash='a'.repeat(64);
const tx={id:legacy,accountId:a,portfolioId:p,symbol:'SYNTH',date:'2025-01-01',type:'buy',quantity:10,price:1,total:10,currency:'USD'} as InvestmentTransaction;
const split:SplitScope={accountId:a,portfolioId:p,sourceAuthority:'immutable_split_adjusted_raw_source',completeAccountCash:false,netRealized:'unavailable',facts:[{sourceId:source,legacyId:legacy,sourceHash:hash,accountId:a,portfolioId:p,symbol:'SYNTH',date:'2025-01-01',type:'buy',quantity:'10',cashAmount:'37.5',cashCurrency:'SAR',authority:'immutable_split_adjusted_raw_source'}]};
const gross:VerifiedTradeSettlementScope={accountId:a,scope:{portfolioId:p,referenceFxSarPerUsd:'3.75',referenceFxKind:'finova_reference_not_execution_fx',symbols:[{symbol:'SYNTH',state:'verified_gross_basis',auditId:'audit',fifoRealizedExactUsd:'0',finalQuantity:'2',exactBasisSource:'verified_split_adjusted_source_facts',expectedWacBasis:{numerator:'10',denominator:'1'},expectedWacAverage:{numerator:'5',denominator:'1'},executionRows:[{id:source,sourceHash:hash,date:'2025-01-01',time:'09:00:00',rank:0,type:'buy',quantity:'2',displayedPriceUsd:'5',sourceReportedCashSar:'37.5'}]}]}};
const run=(transactions:InvestmentTransaction[],scopes:SplitScope[])=>projectGroupedHistoricalSettlement({accountId:a,transactions,tradeScopes:[gross],groupScopes:[],nativeScopes:[],splitScopes:scopes});
describe('exact corrected split raw settlement',()=>{
 it('counts raw original units/source cash once, never normalized gross or FX',()=>{const r=run([tx],[split]);expect(r.verifiedRowCount).toBe(1);expect(r.splitLegacyRowsVerified).toBe(1);expect(r.groupedLegacyRowsVerified).toBe(0);expect(r.verifiedNativeSubtotal?.SAR).toEqual({numerator:'-75',denominator:'2'});expect(r.notPortfolioRoi).toBe(true);expect(r.missingRowIds).toEqual([]);});
 it('rejects stale raw quantity and missing scope without substituting normalized values',()=>{expect(run([{...tx,quantity:2}],[split]).verifiedRowCount).toBe(0);expect(run([tx],[]).verifiedRowCount).toBe(0);});
 it('rejects duplicate source and legacy claims',()=>{const r=run([tx],[split,split]);expect(r.verifiedRowCount).toBe(0);expect(r.rejectedGroupClaimIds.length).toBe(2);});
});
