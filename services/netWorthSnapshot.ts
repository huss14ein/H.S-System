import type { SupabaseClient } from '@supabase/supabase-js';
import { recordSarPerUsdForCalendarDay } from './fxDailySeries';
import { bucketSumMatchesNetWorth } from './netWorthReconciliation';
import { fetchLatestNetWorthSnapshotRevisions } from './reconciliation/snapshotRevisions';

const KEY = 'finova_nw_snapshots_v2';
let sessionOwner: string | null = null;
export function setNetWorthSessionOwner(userId: string | null): void {
  if (sessionOwner !== userId) serverLockedMonths.clear();
  sessionOwner = userId;
}
export function isNetWorthSessionOwner(userId: string): boolean { return !!userId && sessionOwner === userId; }
const ownedKey = (key: string, userId: string) => `${key}_${userId}`;
/** One-time localStorage backfill: stamp legacy rows that predate explicit bucket schema versioning. */
const SCHEMA_BACKFILL_KEY = 'finova_nw_buckets_schema_backfill_v1';
/** ~6 years of monthly points at one snapshot per month (cap prevents unbounded localStorage growth). */
const MAX = 72;

/** Legacy stored buckets: Sukuk under Assets was included in `physicalAndCommodities`. */
export const NW_BUCKETS_SCHEMA_LEGACY = 1;
/** Current: Sukuk under Assets is included in `investments`; optional `sukukSar` on buckets for audit. */
export const NW_BUCKETS_SCHEMA_V2 = 2;

export interface NetWorthSnapshot {
  at: string;
  netWorth: number;
  /** SAR per 1 USD at capture — feeds historical FX series for charts/KPIs. */
  sarPerUsd?: number;
  /**
   * How `buckets` were classified. Absent on old rows → treated as {@link NW_BUCKETS_SCHEMA_LEGACY} when `buckets` exists.
   */
  bucketsSchemaVersion?: number;
  buckets?: {
    cash: number;
    investments: number;
    physicalAndCommodities: number;
    receivables: number;
    liabilities: number;
    /** SAR — optional audit trail (schema v2+). */
    sukukSar?: number;
    /**
     * Rewards/points memo bucket (SAR). Absent on rows captured before rewards existed —
     * those rows also excluded rewards from `netWorth`, so the bucket identity still holds.
     */
    rewards?: number;
  };
}

function normalizeSnapshotRead(s: NetWorthSnapshot): NetWorthSnapshot {
  return {
    ...s,
    bucketsSchemaVersion: s.bucketsSchemaVersion ?? (s.buckets ? NW_BUCKETS_SCHEMA_LEGACY : undefined),
  };
}

export type NetWorthSyncContext = {
  supabase: SupabaseClient;
  userId: string;
};

function snapshotDayFromAt(iso: string): string {
  return iso.slice(0, 10);
}

/** Upsert one snapshot row (one row per user per calendar day). */
export async function upsertNetWorthSnapshotServer(
  client: SupabaseClient,
  userId: string,
  snap: NetWorthSnapshot,
): Promise<void> {
  const day = snapshotDayFromAt(snap.at);
  const { error } = await client.from('net_worth_snapshots').upsert(
    {
      user_id: userId,
      snapshot_day: day,
      captured_at: snap.at,
      net_worth: snap.netWorth,
      buckets: snap.buckets ?? null,
      sar_per_usd: snap.sarPerUsd ?? null,
    },
    { onConflict: 'user_id,snapshot_day' },
  );
  if (error) console.warn('net_worth_snapshots upsert:', error.message);
}

function serverRowToSnapshot(row: {
  snapshot_day: string;
  captured_at: string;
  net_worth: number;
  buckets?: unknown;
  sar_per_usd?: number | null;
}): NetWorthSnapshot {
  const raw = row.buckets as (NetWorthSnapshot['buckets'] & { _schema?: number }) | null | undefined;
  const schemaFromJson = raw && typeof (raw as { _schema?: unknown })._schema === 'number' ? (raw as { _schema: number })._schema : undefined;
  const buckets =
    raw == null
      ? undefined
      : {
          cash: Number(raw.cash) || 0,
          investments: Number(raw.investments) || 0,
          physicalAndCommodities: Number(raw.physicalAndCommodities) || 0,
          receivables: Number(raw.receivables) || 0,
          liabilities: Number(raw.liabilities) || 0,
          sukukSar: raw.sukukSar != null && Number.isFinite(Number(raw.sukukSar)) ? Number(raw.sukukSar) : undefined,
          rewards: raw.rewards != null && Number.isFinite(Number(raw.rewards)) ? Number(raw.rewards) : undefined,
        };
  return normalizeSnapshotRead({
    at: row.captured_at || `${row.snapshot_day}T12:00:00.000Z`,
    netWorth: Number(row.net_worth),
    sarPerUsd: row.sar_per_usd != null && Number.isFinite(Number(row.sar_per_usd)) ? Number(row.sar_per_usd) : undefined,
    buckets,
    bucketsSchemaVersion: schemaFromJson,
  });
}

function mergeSnapshotsByDay(snapshots: NetWorthSnapshot[]): NetWorthSnapshot[] {
  const byDay = new Map<string, NetWorthSnapshot>();
  for (const s of snapshots) {
    const day = snapshotDayFromAt(s.at);
    const prev = byDay.get(day);
    if (!prev) {
      byDay.set(day, s);
      continue;
    }
    const tNew = new Date(s.at).getTime();
    const tPrev = new Date(prev.at).getTime();
    if (tNew >= tPrev) byDay.set(day, s);
  }
  return Array.from(byDay.values()).sort((a, b) => new Date(b.at).getTime() - new Date(a.at).getTime());
}

/**
 * Pull server history and merge into localStorage (dedupe by day, keep latest capture).
 * Days restated by a reconciliation adjustment win: the newest `net_worth_snapshot_revisions` row
 * for a day replaces the plain snapshot so corrected history is what charts read.
 */
export async function mergeNetWorthSnapshotsFromServer(client: SupabaseClient, userId: string): Promise<void> {
  try {
    if (sessionOwner !== userId) return;
    const local = listNetWorthSnapshots();
    const { data, error } = await client
      .from('net_worth_snapshots')
      .select('snapshot_day,captured_at,net_worth,buckets,sar_per_usd')
      .eq('user_id', userId)
      .order('captured_at', { ascending: false })
      .limit(500);
    if (error || !data?.length) return;
    const remote = (data as any[]).map((row) => serverRowToSnapshot(row));
    const revisions = await fetchLatestNetWorthSnapshotRevisions(client, userId);
    const restated = revisions.map((rev) =>
      serverRowToSnapshot({
        snapshot_day: rev.snapshotDay,
        captured_at: rev.capturedAt,
        net_worth: rev.netWorth,
        buckets: rev.buckets ?? null,
        sar_per_usd: rev.sarPerUsd ?? null,
      }),
    );
    const restatedDays = new Set(restated.map((s) => snapshotDayFromAt(s.at)));
    const merged = mergeSnapshotsByDay([
      ...restated,
      ...[...local, ...remote].filter((s) => !restatedDays.has(snapshotDayFromAt(s.at))),
    ]);
    if (sessionOwner === userId) localStorage.setItem(ownedKey(KEY, userId), JSON.stringify(merged.slice(0, MAX)));
  } catch (e) {
    console.warn('mergeNetWorthSnapshotsFromServer:', e);
  }
}

export function pushNetWorthSnapshot(
  netWorth: number,
  buckets?: NetWorthSnapshot['buckets'],
  sarPerUsd?: number,
  sync?: NetWorthSyncContext | null,
  expectedOwner?: string,
): void {
  try {
    const userId = sessionOwner;
    if (!userId || (sync?.userId && sync.userId !== userId) || (expectedOwner && expectedOwner !== userId)) return;
    const raw = localStorage.getItem(ownedKey(KEY, userId));
    const arr: NetWorthSnapshot[] = raw ? JSON.parse(raw) : [];
    const last = arr[0];
    const today = new Date().toISOString().slice(0, 10);
    const at = new Date().toISOString();
    const fx = typeof sarPerUsd === 'number' && Number.isFinite(sarPerUsd) && sarPerUsd > 0 ? sarPerUsd : undefined;
    if (fx != null) recordSarPerUsdForCalendarDay(today, fx);
    const nw = Number(netWorth);
    const validNw = Number.isFinite(nw) && nw > 0.5;
    if (buckets && validNw) {
      const balance = bucketSumMatchesNetWorth({ netWorth: nw, buckets });
      if (!balance.matches) return;
    }
    // Never overwrite a good snapshot with a zero mid-hydrate capture.
    if (!validNw && last && last.netWorth > 0.5) return;
    const schemaForRow = buckets ? NW_BUCKETS_SCHEMA_V2 : last?.bucketsSchemaVersion;
    let final: NetWorthSnapshot;
    if (last && last.at.slice(0, 10) === today) {
      final = { at, netWorth: validNw ? nw : last.netWorth, sarPerUsd: fx ?? last.sarPerUsd, buckets: buckets ?? last.buckets, bucketsSchemaVersion: buckets ? NW_BUCKETS_SCHEMA_V2 : schemaForRow };
      arr[0] = final;
    } else {
      if (!validNw) return;
      final = { at, netWorth: nw, sarPerUsd: fx, buckets, bucketsSchemaVersion: buckets ? NW_BUCKETS_SCHEMA_V2 : undefined };
      arr.unshift(final);
    }
    localStorage.setItem(ownedKey(KEY, userId), JSON.stringify(arr.slice(0, MAX)));
    if (sync?.supabase && sync.userId) {
      void upsertNetWorthSnapshotServer(sync.supabase, sync.userId, final);
    }
  } catch {}
}

export function listNetWorthSnapshots(): NetWorthSnapshot[] {
  try {
    const userId = sessionOwner;
    if (!userId) return [];
    const raw = localStorage.getItem(ownedKey(KEY, userId));
    let arr: NetWorthSnapshot[] = raw ? JSON.parse(raw) : [];

    const needsPersistedBackfill =
      typeof localStorage !== 'undefined' &&
      localStorage.getItem(ownedKey(SCHEMA_BACKFILL_KEY, userId)) !== 'done' &&
      arr.some((s) => s.buckets != null && s.bucketsSchemaVersion === undefined);

    if (needsPersistedBackfill) {
      arr = arr.map((s) =>
        s.buckets && s.bucketsSchemaVersion === undefined
          ? { ...s, bucketsSchemaVersion: NW_BUCKETS_SCHEMA_LEGACY }
          : normalizeSnapshotRead(s),
      );
      localStorage.setItem(ownedKey(KEY, userId), JSON.stringify(arr.slice(0, MAX)));
      localStorage.setItem(ownedKey(SCHEMA_BACKFILL_KEY, userId), 'done');
    }

    return arr.map(normalizeSnapshotRead);
  } catch {
    return [];
  }
}

/**
 * Return the snapshot for `dayIso` (YYYY-MM-DD) if present; otherwise return the most recent snapshot
 * strictly before that day. This prevents “missing today snapshot” from breaking charts and comparisons.
 */
export function getSnapshotForDayOrLastBefore(
  dayIso: string,
  snapshots?: NetWorthSnapshot[],
): NetWorthSnapshot | null {
  const day = String(dayIso ?? '').slice(0, 10);
  if (day.length !== 10) return null;
  const snaps = snapshots ?? listNetWorthSnapshots();
  if (!snaps.length) return null;
  // `listNetWorthSnapshots()` is newest-first. Find first snapshot with day <= target.
  for (const s of snaps) {
    const d = snapshotDayFromAt(s.at);
    if (d === day) return s;
    if (d < day) return s;
  }
  return null;
}

/** Create a snapshot (e.g. month-end); same as pushNetWorthSnapshot. */
export function createMonthlySnapshot(
  netWorth: number,
  buckets?: NetWorthSnapshot['buckets'],
  sarPerUsd?: number,
  sync?: NetWorthSyncContext | null,
): void {
  pushNetWorthSnapshot(netWorth, buckets, sarPerUsd, sync);
}

/** Compare two snapshots by date; returns NW change. */
export function compareSnapshots(
  snapshots: NetWorthSnapshot[],
  fromDate: string,
  toDate: string
): { fromNw: number; toNw: number; change: number } | null {
  const from = getSnapshotForDayOrLastBefore(fromDate, snapshots);
  const to = getSnapshotForDayOrLastBefore(toDate, snapshots);
  if (!from || !to) return null;
  return { fromNw: from.netWorth, toNw: to.netWorth, change: to.netWorth - from.netWorth };
}

/** Restore historical view: return snapshot closest to date. */
export function restoreHistoricalView(snapshots: NetWorthSnapshot[], date: string): NetWorthSnapshot | null {
  const target = new Date(date).getTime();
  let best: NetWorthSnapshot | null = null;
  let bestDiff = Infinity;
  snapshots.forEach((s) => {
    const d = new Date(s.at).getTime();
    const diff = Math.abs(d - target);
    if (diff < bestDiff) {
      bestDiff = diff;
      best = s;
    }
  });
  return best;
}

const LOCK_KEY = 'finova_nw_month_lock_v1';

/**
 * Server-sourced period locks (from `data.periodLocks`), cached at module level so
 * non-React reconciliation guards (`isMonthLocked`) can honor the durable DB SOT
 * in addition to the local-only localStorage set. Populated via {@link setServerPeriodLocks}.
 */
const serverLockedMonths = new Set<string>();

/** Replace the server period-lock cache (call from DataContext after hydrating `period_locks`). */
export function setServerPeriodLocks(locks: Array<{ yearMonth: string } | string> | null | undefined): void {
  serverLockedMonths.clear();
  for (const l of locks ?? []) {
    const ym = typeof l === 'string' ? l : l?.yearMonth;
    if (ym) serverLockedMonths.add(String(ym).slice(0, 7));
  }
}

/** Mark a month as locked (no more edits to that month's snapshot). */
export function lockMonthEnd(yearMonth: string): void {
  try {
    if (!sessionOwner) return;
    const raw = localStorage.getItem(ownedKey(LOCK_KEY, sessionOwner));
    const set: string[] = raw ? JSON.parse(raw) : [];
    if (!set.includes(yearMonth)) set.push(yearMonth);
    localStorage.setItem(ownedKey(LOCK_KEY, sessionOwner), JSON.stringify(set));
  } catch {}
}

/** Check if a month is locked (durable server lock OR local-only month-close lock). */
export function isMonthLocked(yearMonth: string): boolean {
  const ym = String(yearMonth ?? '').slice(0, 7);
  if (serverLockedMonths.has(ym)) return true;
  try {
    if (!sessionOwner) return false;
    const raw = localStorage.getItem(ownedKey(LOCK_KEY, sessionOwner));
    const set: string[] = raw ? JSON.parse(raw) : [];
    return set.includes(yearMonth);
  } catch {
    return false;
  }
}
