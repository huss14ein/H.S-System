import {hasOriginalRefundAccounting} from './originalRefundAttribution';
import {requiresExceptionalRecognitionReview,exceptionEconomicStatusHeld} from '../hooks/useExceptionEconomicHold';
import type { FinancialData } from '../types';
import type { PersonalHeadlineNetWorthResult } from './personalNetWorth';
import { buildNetWorthSnapshotFromHeadline, captureNetWorthSnapshotFromHeadline } from './netWorthSnapshotExtended';
import {
  canAutoCaptureNetWorthSnapshot,
  getTrackedQuoteSymbolsFromData,
  quoteRefreshFingerprint,
} from './netWorthSnapshotReadiness';
import { isNetWorthSessionOwner, type NetWorthSyncContext } from './netWorthSnapshot';
import { markAutoNetWorthSnapshotCaptured, shouldThrottleAutoNetWorthSnapshot } from './netWorthSnapshotThrottle';

import { runControlledClientJob } from './scheduledJobControl';
import { bucketSumMatchesNetWorth } from './netWorthReconciliation';

export type AutoNetWorthSnapshotInput = {
  userId: string;
  data: FinancialData;
  headline: PersonalHeadlineNetWorthResult;
  metricsExtendedReady: boolean;
  showHydrateBanner: boolean;
  getAvailableCashForAccount: (accountId: string) => { SAR: number; USD: number };
  isRefreshing: boolean;
  hasQueuedPriceRefresh: () => boolean;
  symbolQuoteUpdatedAt: Record<string, string | undefined>;
  isLive: boolean;
  sync?: NetWorthSyncContext | null;
};

/** Auto-capture using the displayed canonical headline (no independent recompute). */
export async function tryAutoCaptureNetWorthSnapshot(input: AutoNetWorthSnapshotInput): Promise<boolean> {
  if (!isNetWorthSessionOwner(input.userId)||hasOriginalRefundAccounting(input.data)) return false;
  const nw = input.headline.netWorth;
  if (!Number.isFinite(nw) || nw <= 0.5) return false;

  const snapshotReady = canAutoCaptureNetWorthSnapshot({
    showHydrateBanner: input.showHydrateBanner,
    isRefreshing: input.isRefreshing,
    hasQueuedPriceRefresh: input.hasQueuedPriceRefresh,
    symbolQuoteUpdatedAt: input.symbolQuoteUpdatedAt,
    isLive: input.isLive,
    data: input.data,
    metricsExtendedReady: input.metricsExtendedReady,
    getAvailableCashForAccount: input.getAvailableCashForAccount,
  });
  if (!snapshotReady) return false;

  const quoteFp = quoteRefreshFingerprint(
    getTrackedQuoteSymbolsFromData(input.data),
    input.symbolQuoteUpdatedAt,
  );

  const client=input.sync?.supabase;
  if(!client||input.sync?.userId!==input.userId)return false;
  try{const {data,error}=await client.rpc('read_my_retirement_provider_scope');if(error||data!==false)return false;}catch{return false;}
  // Existing automatic entry points share a durable monthly claim. Never make a
  // stale aggregate snapshot when material investment evidence is unresolved.
  if(input.data.retirementProviderScopeHeld||input.data.accounts?.some(a=>a.type==='Investment')||input.data.investments?.length||input.data.investmentTransactions?.length||input.data.sukukPositions?.length||input.data.pensionAccounts?.length||input.data.commodityHoldings?.length||input.data.assets?.some(a=>a.type==='Islamic finance instruments'))return false;
  try{const {data,error}=await client.rpc('read_source_native_recovery');if(error||!Array.isArray(data)||data.length)return false;}catch{return false;}
  if(requiresExceptionalRecognitionReview(input.data)){try{const {data,error}=await client.rpc('exception_economic_status');if(error||!Array.isArray(data)||data.length===0||exceptionEconomicStatusHeld(data))return false;}catch{return false;}}
  if(!isNetWorthSessionOwner(input.userId))return false;
  if(shouldThrottleAutoNetWorthSnapshot(input.userId,nw,undefined,quoteFp))return false;
  return runControlledClientJob(client,'net_worth_snapshot',async()=>{
    if(!isNetWorthSessionOwner(input.userId))return 'data_held';
    const snap=buildNetWorthSnapshotFromHeadline(input.headline,input.data);
    if(!bucketSumMatchesNetWorth(snap).matches||!Number.isFinite(snap.netWorth)||snap.netWorth<=0.5)return 'data_held';
    const {error}=await client.from('net_worth_snapshots').upsert({user_id:input.userId,snapshot_day:snap.at.slice(0,10),captured_at:snap.at,net_worth:snap.netWorth,buckets:snap.buckets??null,sar_per_usd:snap.sarPerUsd??null},{onConflict:'user_id,snapshot_day'});
    if(error)throw new Error('Automatic snapshot storage failed');
    if(!isNetWorthSessionOwner(input.userId))return 'data_held';
    captureNetWorthSnapshotFromHeadline(input.headline,input.data,null,input.userId);
    markAutoNetWorthSnapshotCaptured(input.userId,snap.netWorth,quoteFp);return 'completed';
  });
}
