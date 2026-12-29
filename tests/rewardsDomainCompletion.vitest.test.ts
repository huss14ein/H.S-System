/**
 * Rewards domain completion — wiring + behavior guards (phase E2E).
 * Trace: types → hydrate keys → DataContext hydrate → Rewards page → pageActions →
 * income/expense exclusion → memo NW value → Zakat exclusion.
 */
import { describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import type { FinancialData, RewardsAccount } from '../types';
import {
  sumRewardsFiatSar,
  sumRewardsZakatableSar,
  isRewardsLedgerCategory,
  REWARDS_STATEMENT_CREDIT_CATEGORY,
  REWARDS_CASH_DEPOSIT_CATEGORY,
  planFifoLotConsumption,
} from '../services/rewards';
import { bucketSumMatchesNetWorth } from '../services/netWorthReconciliation';
import { buildNotificationsDataFingerprint } from '../services/budgetSpendFingerprint';

const read = (rel: string) => readFileSync(join(process.cwd(), rel), 'utf8');

function makeData(accounts: Partial<RewardsAccount>[]): FinancialData {
  return {
    rewardsAccounts: accounts.map((a, i) => ({
      id: a.id ?? `r${i}`,
      providerName: a.providerName ?? 'Qitaf',
      rewardType: a.rewardType ?? 'points',
      unitLabel: a.unitLabel ?? 'points',
      fiatCurrency: a.fiatCurrency ?? 'SAR',
      pointsPerFiatUnit: a.pointsPerFiatUnit ?? 100,
      currentBalance: a.currentBalance ?? 0,
      templateKey: a.templateKey,
      archived: a.archived ?? false,
    })) as RewardsAccount[],
    settings: {},
  } as unknown as FinancialData;
}

describe('rewardsDomainCompletion', () => {
  it('types.ts declares rewards + foundation shapes', () => {
    const types = read('types.ts');
    expect(types).toContain('export interface RewardsAccount');
    expect(types).toContain('export interface RewardsTransaction');
    expect(types).toContain('export interface RewardsTxLink');
    expect(types).toContain('rewardsAccounts?: RewardsAccount[]');
    expect(types).toContain('rewardsTransactions?: RewardsTransaction[]');
  });

  it('workspaceHydrateTiers registers rewards hydrate keys', () => {
    const tiers = read('services/workspaceHydrateTiers.ts');
    expect(tiers).toContain("'rewardsAccounts'");
    expect(tiers).toContain("'rewardsTransactions'");
    expect(tiers).toContain("'rewardsTxLinks'");
    expect(tiers).toContain("'rewardsLots'");
  });

  it('DataContext hydrates rewards tables via optional selects', () => {
    const ctx = read('context/DataContext.tsx');
    expect(ctx).toContain("db.from('rewards_accounts')");
    expect(ctx).toContain("db.from('rewards_transactions')");
    expect(ctx).toContain('rewardsAccounts: patch.rewardsAccounts');
  });

  it('Rewards page reads and mutates only through owner-scoped source RPCs', () => {
    const page = read('pages/Rewards.tsx');
    expect(page).toContain('read_my_source_rewards');
    expect(page).toContain('apply_my_source_reward_event');
    expect(page).toContain('export default function Rewards');
    expect(page).not.toContain('redeemRewards(');
    expect(page).toMatch(/emergency\s*fund/i);
  });

  it('pageActions whitelists Rewards actions', () => {
    const actions = read('utils/pageActions.ts');
    expect(actions).toContain("page === 'Rewards'");
    expect(actions).toContain('open-create-reward');
    expect(actions).toContain('open-earn');
    expect(actions).toContain('open-redeem');
    expect(actions).toContain('open-rewards-expire');
  });

  it('rewards ledger categories are excluded from income/expense cashflow KPIs', () => {
    const filters = read('services/transactionFilters.ts');
    expect(filters).toContain('isRewardsLedgerCategory');
    expect(isRewardsLedgerCategory(REWARDS_STATEMENT_CREDIT_CATEGORY)).toBe(true);
    expect(isRewardsLedgerCategory(REWARDS_CASH_DEPOSIT_CATEGORY)).toBe(true);
    expect(isRewardsLedgerCategory('Salary')).toBe(false);
  });

  it('sumRewardsFiatSar values cash + points and honors NW toggle', () => {
    const data = makeData([
      { rewardType: 'cash', currentBalance: 250, fiatCurrency: 'SAR' },
      { rewardType: 'points', currentBalance: 10000, pointsPerFiatUnit: 100 },
    ]);
    // 250 cash + (10000 points / 100) = 250 + 100 = 350
    expect(sumRewardsFiatSar(data, 3.75)).toBe(350);
    expect(sumRewardsFiatSar(data, 3.75, { includeInNetWorth: false })).toBe(0);
  });

  it('new source-native points without provider conversion are not assigned a cash value', () => {
    const data=makeData([{rewardType:'points',currentBalance:1000,pointsPerFiatUnit:1,templateKey:'source_native_unvalued'}]);
    expect(sumRewardsFiatSar(data)).toBe(0);
  });

  it('rewards are always excluded from Zakat until redeemed (sumRewardsZakatableSar === 0)', () => {
    const data = makeData([{ rewardType: 'cash', currentBalance: 999999 }]);
    expect(sumRewardsZakatableSar(data, 3.75)).toBe(0);
  });

  it('Zakat page never sources its base from the rewards-inclusive NW breakdown', () => {
    const zakat = read('pages/Zakat.tsx');
    expect(zakat).not.toContain('computePersonalNetWorthBreakdownSAR');
    expect(zakat).not.toContain('sumRewardsFiatSar');
  });

  it('bucket reconciliation counts the rewards bucket so NW identity holds', () => {
    const buckets = {
      cash: 1000,
      investments: 2000,
      physicalAndCommodities: 0,
      receivables: 0,
      liabilities: -500,
      rewards: 350,
    };
    const nw = 1000 + 2000 - 500 + 350;
    const r = bucketSumMatchesNetWorth({ netWorth: nw, buckets });
    expect(r.matches).toBe(true);
    expect(r.componentsSum).toBe(nw);
    // Pre-rewards rows omit the bucket and also omit it from netWorth — identity still holds.
    const legacy = bucketSumMatchesNetWorth({
      netWorth: 2500,
      buckets: { ...buckets, rewards: undefined },
    });
    expect(legacy.matches).toBe(true);
  });

  it('rewards flow into the headline buckets, today snapshot, and are persisted on snapshots', () => {
    const nw = read('services/personalNetWorth.ts');
    expect(nw).toContain('rewardsSar: b.rewards ?? 0');
    const snap = read('services/netWorthSnapshot.ts');
    expect(snap).toMatch(/rewards\?: number/);
    const ext = read('services/netWorthSnapshotExtended.ts');
    expect(ext).toContain('buckets.rewards');
  });

  it('net worth composition surfaces render the rewards bucket', () => {
    const analytics = read('components/charts/NetWorthCompositionChart.tsx');
    expect(analytics).toContain('dataKey="Rewards"');
    expect(analytics).toContain('rewards: liveBuckets.rewards ?? 0');
    const dashboard = read('components/dashboard/NetWorthCompositionChart.tsx');
    expect(dashboard).toContain('buckets.rewards');
    const cockpit = read('components/charts/NetWorthCockpit.tsx');
    expect(cockpit).toContain('todaySnapshot.rewardsSar');
  });

  it('notifications recompute when rewards balances, expiry, or status change', () => {
    const fp = read('services/budgetSpendFingerprint.ts');
    expect(fp).toContain('rewardsAccounts?:');
    expect(fp).toContain('nearestRewardExpiryDays');
    expect(fp).toContain('incompleteRewards');
    const ctx = read('context/NotificationsContext.tsx');
    expect(ctx).toContain('data?.rewardsAccounts');
    expect(ctx).toContain('data?.rewardsTransactions');
  });

  it('fingerprint changes when a reward is earned or a redemption goes incomplete', () => {
    const base = { budgets: [], goals: [], transactions: [] };
    const empty = buildNotificationsDataFingerprint(base);
    const earned = buildNotificationsDataFingerprint({
      ...base,
      rewardsAccounts: [{ id: 'r1', currentBalance: 5000 }],
    });
    expect(earned).not.toBe(empty);
    const incomplete = buildNotificationsDataFingerprint({
      ...base,
      rewardsAccounts: [{ id: 'r1', currentBalance: 5000 }],
      rewardsTransactions: [{ id: 't1', status: 'incomplete' }],
    });
    expect(incomplete).not.toBe(earned);
  });

  it('fingerprint changes when a salary transaction amount is edited at same row count', () => {
    const base = {
      budgets: [],
      goals: [],
      transactions: [{ date: '2026-07-01', amount: 10000, type: 'Income', category: 'Salary' }],
    };
    const before = buildNotificationsDataFingerprint(base);
    const after = buildNotificationsDataFingerprint({
      ...base,
      transactions: [{ date: '2026-07-01', amount: 12000, type: 'Income', category: 'Salary' }],
    });
    expect(after).not.toBe(before);
  });

  it('source-backed reversal preserves bank legs and rejects legacy client mutation', () => {
    const orch = read('services/rewards/orchestrator.ts');
    const sql = read('supabase/test-only/finova_rewards_source_lifecycle.sql');
    expect(orch).not.toContain('await deps.deleteTransaction');
    expect(orch).toContain('Legacy client mutation held');
    expect(sql).toContain('Exact unreversed prior redemption required');
    expect(sql).toContain('Exact signed settlement amount and reversal account required');
    expect(sql).toContain('Restored quantity exceeds original source lot');
    expect(read('pages/Rewards.tsx')).toContain('Record source reversal');
  });

  it('period locks block ordinary cash and investment mutations in DataContext', () => {
    const ctx = read('context/DataContext.tsx');
    expect(ctx).toContain('assertPeriodUnlocked');
    expect(ctx).toContain("add transactions");
    expect(ctx).toContain("edit transactions");
    const cancel=ctx.slice(ctx.indexOf('const deleteTransaction = async'),ctx.indexOf('// --- Recurring transactions ---'));
    expect(cancel).toContain("rpc('apply_my_manual_ledger_transition'");
    expect(cancel).toContain("action:'cancel',confirmed:true");
    expect(cancel).not.toMatch(/\.delete\(/);
    const ledger=read('supabase/test-only/finova_manual_dated_ledger.sql');
    expect(ledger).toContain("public.period_locks where user_id=p_user and year_month=to_char(p_date,'YYYY-MM')");
    expect(ledger).toContain('perform public.finova_manual_source_window');
    expect(ledger).toContain('Original date is future, missing or locked');
    expect(ctx).toContain("record investment trades");
    expect(ctx).toContain("delete investment ledger rows");
    expect(ctx).toContain("edit investment ledger rows");
    expect(ctx).toContain("move investment ledger rows into");
  });

  it('Dashboard and Goals surface available liquidity from canonical metrics', () => {
    const dash = read('pages/Dashboard.tsx');
    expect(dash).toContain("title=\"Available Liquidity\"");
    expect(dash).toContain('availableLiquiditySar');
    const goals = read('pages/Goals.tsx');
    expect(goals).toContain('availableLiquiditySar');
    expect(goals).toContain('Available liquidity');
  });

  it('Settings exposes emergencyFundMonthsTarget and emergency fund metrics honor it', () => {
    const settings = read('pages/Settings.tsx');
    expect(settings).toContain('emergencyFundMonthsTarget');
    const ef = read('hooks/useEmergencyFund.ts');
    expect(ef).toContain('emergencyFundMonthsTarget');
  });

  it('rewards net-worth toggle and emergency-fund target persist to the settings row', () => {
    const ctx = read('context/DataContext.tsx');
    // Written on save, not just hydrated on read.
    expect(ctx).toContain('row.include_rewards_in_net_worth');
    expect(ctx).toContain('row.emergency_fund_months_target');
    expect(ctx).toContain('clampEmergencyFundMonthsTarget');
    const migration = read('supabase/migrations/20260726210000_settings_rewards_and_emergency_fund.sql');
    expect(migration).toContain('add column if not exists include_rewards_in_net_worth');
    expect(migration).toContain('add column if not exists emergency_fund_months_target');
    expect(migration).not.toMatch(/drop\s+table|truncate|drop\s+column/i);
  });

  it('native source earn opens lots and redeem atomically consumes eligible lots', () => {
    const sql=read('supabase/test-only/finova_rewards_source_lifecycle.sql');
    expect(sql).toContain('Insufficient eligible native source lots');
    expect(sql).toContain('order by expires_on nulls last');
    expect(sql).toContain('Native lot closure mismatch');
    expect(sql).toContain('insert into public.rewards_lots');
    expect(read('pages/Rewards.tsx')).toContain('Cross-provider conversion or transfer remains held');
  });

  it('planFifoLotConsumption is soonest-expiry-first and rejects short lots', () => {
    const lots = [
      {
        id: 'late',
        accountId: 'a1',
        earnTxId: 'e2',
        quantityRemaining: 40,
        expiresOn: '2026-12-01',
        createdAt: '2026-01-02',
      },
      {
        id: 'soon',
        accountId: 'a1',
        earnTxId: 'e1',
        quantityRemaining: 30,
        expiresOn: '2026-08-01',
        createdAt: '2026-01-01',
      },
    ];
    const ok = planFifoLotConsumption(lots as any, 'a1', 50);
    expect(ok.ok).toBe(true);
    if (ok.ok) {
      expect(ok.updates).toEqual([
        { id: 'soon', quantityRemaining: 0 },
        { id: 'late', quantityRemaining: 20 },
      ]);
    }
    const short = planFifoLotConsumption(lots as any, 'a1', 100);
    expect(short.ok).toBe(false);
  });

  it('HoldingLotsPanel is on the main holding detail modal', () => {
    const inv = read('pages/Investments.tsx');
    expect(inv).toContain("import HoldingLotsPanel");
    expect(inv).toContain('<HoldingLotsPanel');
  });

  it('rewards-expiry-scan requires a cron secret (no anon service-role abuse)', () => {
    const fn = read('supabase/functions/rewards-expiry-scan/index.ts');
    expect(fn).toContain('REWARDS_EXPIRY_SCAN_SECRET');
    expect(fn).toContain('x-rewards-expiry-secret');
    expect(fn).toContain("error:'Unauthorized'},401");
    expect(fn).toContain('driveRewardsExpiry');
    const atomic=read('supabase/test-only/finova_atomic_rewards_expiry.sql');
    expect(atomic).toContain('l.user_id=p_user');
    expect(atomic).toContain("public.finova_job_owner(p_user)");
    expect(atomic).toContain('lock table public.rewards_accounts,public.rewards_lots,public.rewards_transactions');
    expect(atomic).toContain('grant execute on function public.list_service_finova_rewards_expiry_users(),public.execute_service_finova_rewards_expiry(uuid,uuid) to service_role');
  });

  it('atomic source writer rolls back partial changes; Rewards busy uses try/finally', () => {
    const sql=read('supabase/test-only/finova_rewards_source_lifecycle.sql');
    expect(sql).toContain('lock table public.rewards_accounts');
    expect(sql).toContain('Native lot closure mismatch');
    const page=read('pages/Rewards.tsx');
    expect(page).toMatch(/}\s*finally\s*{/);
    expect(page).toContain('setBusy(false)');
  });

  it('async canonical metrics merge liquidity slices and overlay preserves them', () => {
    const asyncPath = read('services/canonicalFinancialMetricsAsync.ts');
    expect(asyncPath).toContain('computeLiquiditySlices');
    const overlay = read('hooks/canonicalFinancialMetricsBundle.ts');
    expect(overlay).toContain('availableLiquiditySar: live.availableLiquiditySar');
    expect(overlay).toContain('rewardsSar: live.rewardsSar');
  });
});
