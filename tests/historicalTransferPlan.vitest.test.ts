import { describe, expect, it } from 'vitest';
import { previewHistoricalTransfer, type TransferLeg } from '../services/reconciliation/historicalTransferPlan';
const side = { cutoffBalanceMinor: 10000, currentBalanceMinor: 10000, subsequentPosted: [] };
const debit: TransferLeg = {accountId: 'bank', postedDate: '2026-07-05', statementReference: 'bank-posted', signedAmountMinor: -472300, currency: 'SAR', storedMatchCount: 0, statementMatchCount: 1, statement: side, ledger: side, statementComplete: true, ledgerComplete: true};
const credit: TransferLeg = {...debit, accountId: 'broker', postedDate: '2026-07-06', statementReference: 'broker-posted', signedAmountMinor: 472300};
const req = {debit, credit, cutoff: '2026-12-18', currentCutoff: '2026-12-22', independentlyVerifiedPair: true, closedPeriods: []};
describe('historical transfer safe plan', () => {
 it('preserves both posting dates and never applies cash twice', () => expect(previewHistoricalTransfer(req)).toMatchObject({ok:true,kind:'history_only',principalMinor:472300,cashDeltaMinor:0,legs:[{postedDate:'2026-07-05'},{postedDate:'2026-07-06'}]}));
 it('blocks incomplete independent corroboration', () => expect(previewHistoricalTransfer({...req,independentlyVerifiedPair:false})).toMatchObject({ok:false}));
 it('blocks a one-sided existing transfer', () => expect(previewHistoricalTransfer({...req,credit:{...credit,storedMatchCount:1}})).toMatchObject({ok:false}));
 it('blocks duplicate external source', () => expect(previewHistoricalTransfer({...req,debit:{...debit,statementMatchCount:2}})).toMatchObject({ok:false}));
 it('blocks unverified later movement', () => expect(previewHistoricalTransfer({...req,credit:{...credit,ledgerComplete:false}})).toMatchObject({ok:false}));
 it('blocks the current cash mismatch even when transfer is verified', () => expect(previewHistoricalTransfer({...req,credit:{...credit,ledger:{...side,cutoffBalanceMinor:9900,currentBalanceMinor:9900}}})).toMatchObject({ok:false}));
 it('blocks closed calendar month', () => expect(previewHistoricalTransfer({...req,closedPeriods:['2026-07']})).toMatchObject({ok:false}));
 it('blocks unequal legs', () => expect(previewHistoricalTransfer({...req,credit:{...credit,signedAmountMinor:472301}})).toMatchObject({ok:false}));
 it('blocks invalid posting date', () => expect(previewHistoricalTransfer({...req,credit:{...credit,postedDate:'2026-06-31'}})).toMatchObject({ok:false}));
 it('blocks currency mismatch rather than assume exchange rate', () => expect(previewHistoricalTransfer({...req,credit:{...credit,currency:'USD'}})).toMatchObject({ok:false}));
 it('blocks same account', () => expect(previewHistoricalTransfer({...req,credit:{...credit,accountId:'bank'}})).toMatchObject({ok:false}));
});
