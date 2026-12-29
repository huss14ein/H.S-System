/**
 * Persists last successful equity quotes in localStorage so we reuse them between sessions
 * and optionally skip network refreshes while entries are fresh (reduces Finnhub / provider usage).
 */

import { canonicalQuoteLookupKey, expandLiveQuotesForRequestedSymbols, type LiveQuoteRow } from './finnhubService';
import { isTadawulQuoteSymbol } from './marketQuoteRouting';
import { sanitizeLiveQuoteRow } from './tadawulQuoteSanity';
import type { SimulatedPriceMap } from './investmentPlatformCardMetrics';

export const QUOTE_CACHE_STORAGE_KEY = 'finova-quote-cache-v1';

/** Default: refresh a symbol at most once per 15 minutes unless user forces refresh. */
export const QUOTE_CACHE_TTL_MS = 15 * 60 * 1000;

export type CachedQuoteRow = LiveQuoteRow & { fetchedAt: number };

type PersistedFile = {
  v: 1;
  /** Multiple keys may reference the same quote (user symbol + canonical); values share fetchedAt. */
  rows: Record<string, CachedQuoteRow>;
};

function safeParse(raw: string | null): PersistedFile | null {
  if (!raw) return null;
  try {
    const j = JSON.parse(raw) as PersistedFile;
    if (j?.v !== 1 || !j.rows || typeof j.rows !== 'object') return null;
    return j;
  } catch {
    return null;
  }
}

export function loadQuoteCacheRows(): Record<string, CachedQuoteRow> {
  if (typeof localStorage === 'undefined') return {};
  const f = safeParse(localStorage.getItem(QUOTE_CACHE_STORAGE_KEY));
  return f?.rows ?? {};
}

/** Price triples only (MarketDataContext shape) — no timestamps. */
export function cacheRowsToSimulatedMap(rows: Record<string, CachedQuoteRow>): SimulatedPriceMap {
  const out: SimulatedPriceMap = {};
  for (const [k, v] of Object.entries(rows)) {
    if (!Number.isFinite(v.price) || v.price <= 0) continue;
    const row = { price: v.price, change: v.change ?? 0, changePercent: v.changePercent ?? 0 };
    const safe = isTadawulQuoteSymbol(k) ? sanitizeLiveQuoteRow(k, row) : row;
    if (!safe) continue;
    out[k] = { price: safe.price, change: safe.change ?? 0, changePercent: safe.changePercent ?? 0 };
  }
  return out;
}

export function isQuoteFresh(entry: CachedQuoteRow | undefined, ttlMs: number = QUOTE_CACHE_TTL_MS): boolean {
  if (!entry || !Number.isFinite(entry.fetchedAt)) return false;
  const age=Date.now()-entry.fetchedAt;
  return age>=0&&age<ttlMs;
}

/**
 * Symbols that need a live fetch: missing from cache or older than TTL (checked via canonical + aliases).
 */
/**
 * Symbols to request from live providers. Manual refresh passes `forceFetch: true` so
 * user-initiated sync always hits the network even when cache TTL has not expired.
 */
export function resolveSymbolsToLiveFetch(
  requestedSymbols: string[],
  rows: Record<string, CachedQuoteRow>,
  options?: { forceFetch?: boolean; ttlMs?: number },
): string[] {
  if (options?.forceFetch) {
    const out: string[] = [];
    const seen = new Set<string>();
    for (const raw of requestedSymbols) {
      const s = (raw || '').trim();
      if (!s || seen.has(s)) continue;
      seen.add(s);
      out.push(s);
    }
    return out;
  }
  return symbolsNeedingLiveFetch(requestedSymbols, rows, options?.ttlMs ?? QUOTE_CACHE_TTL_MS);
}

export function symbolsNeedingLiveFetch(
  requestedSymbols: string[],
  rows: Record<string, CachedQuoteRow>,
  ttlMs: number = QUOTE_CACHE_TTL_MS,
): string[] {
  const need: string[] = [];
  const seen = new Set<string>();
  for (const raw of requestedSymbols) {
    const s = (raw || '').trim();
    if (!s || seen.has(s)) continue;
    seen.add(s);
    const candidates = [s, s.toUpperCase(), canonicalQuoteLookupKey(s)];
    let fresh = false;
    for (const k of candidates) {
      const e = rows[k];
      if (isQuoteFresh(e, ttlMs)) {
        fresh = true;
        break;
      }
    }
    if (!fresh) need.push(s);
  }
  return need;
}

/**
 * Merge API result into persisted rows (updates fetchedAt), duplicate aliases via expandLiveQuotes.
 */
export function upsertCacheFromLiveQuotes(
  prior: Record<string, CachedQuoteRow>,
  requestedSymbols: string[],
  live: Record<string, LiveQuoteRow>,
): Record<string, CachedQuoteRow> {
  const expanded = expandLiveQuotesForRequestedSymbols(requestedSymbols, live);
  const now = Date.now();
  const next = { ...prior };
  for (const [k, row] of Object.entries(expanded)) {
    if (!row || !Number.isFinite(row.price) || row.price <= 0) continue;
    const safe = isTadawulQuoteSymbol(k) ? sanitizeLiveQuoteRow(k, row) : row;
    if (!safe) continue;
    next[k] = {
      price: safe.price,
      change: safe.change ?? 0,
      changePercent: safe.changePercent ?? 0,
      fetchedAt: now,
    };
  }
  return next;
}

export function saveQuoteCacheRows(rows: Record<string, CachedQuoteRow>): void {
  if (typeof localStorage === 'undefined') return;
  try {
    const payload: PersistedFile = { v: 1, rows };
    localStorage.setItem(QUOTE_CACHE_STORAGE_KEY, JSON.stringify(payload));
  } catch {
    /* quota — ignore */
  }
}

/**
 * Sanitize provider rows (Tadawul unit prices) before display or persistence.
 */
export function sanitizeLiveQuoteBatch(
  raw: Record<string, LiveQuoteRow>,
): Record<string, LiveQuoteRow> {
  const sanitized: Record<string, LiveQuoteRow> = {};
  for (const [k, row] of Object.entries(raw)) {
    if (!row || typeof row.price!=='number' || !Number.isFinite(row.price) || row.price<=0 ||
      !Number.isFinite(row.change) || !Number.isFinite(row.changePercent)) continue;
    const safe = isTadawulQuoteSymbol(k) ? sanitizeLiveQuoteRow(k, row) : row;
    if (safe) sanitized[k] = safe;
  }
  return sanitized;
}

/**
 * Sanitize + persist one live batch (single choke point for equity fetches).
 */
export function persistSanitizedLiveQuotes(
  requestedSymbols: string[],
  rawLive: Record<string, LiveQuoteRow>,
  prior: Record<string, CachedQuoteRow> = loadQuoteCacheRows(),
): Record<string, CachedQuoteRow> {
  const sanitized = sanitizeLiveQuoteBatch(rawLive);
  return persistFetchedLiveQuotes(prior, requestedSymbols, sanitized);
}

/**
 * Merge a live API batch into persisted storage and save immediately.
 * Call after every successful provider fetch (full, platform, or symbol batch).
 */
export function persistFetchedLiveQuotes(
  prior: Record<string, CachedQuoteRow>,
  requestedSymbols: string[],
  live: Record<string, LiveQuoteRow>,
): Record<string, CachedQuoteRow> {
  const requested = Array.from(
    new Set([
      ...requestedSymbols.map((s) => (s || '').trim()).filter(Boolean),
      ...Object.keys(live).map((k) => (k || '').trim()).filter(Boolean),
    ]),
  );
  if (requested.length === 0 || Object.keys(live).length === 0) return prior;
  const next = upsertCacheFromLiveQuotes(prior, requested, live);
  saveQuoteCacheRows(next);
  return next;
}

/** Persist commodity / crypto spot rows (same store as equities). */
export function persistCommodityQuotePrices(
  prior: Record<string, CachedQuoteRow>,
  prices: { symbol: string; price: number }[],
): Record<string, CachedQuoteRow> {
  if (!prices.length) return prior;
  const live: Record<string, LiveQuoteRow> = {};
  const symbols: string[] = [];
  for (const p of prices) {
    const sym = (p.symbol || '').trim();
    if (!sym || !Number.isFinite(p.price) || p.price <= 0) continue;
    symbols.push(sym);
    const candidates = [sym, sym.toUpperCase(), canonicalQuoteLookupKey(sym)];
    let prev: CachedQuoteRow | undefined;
    for (const k of candidates) {
      const e = prior[k];
      if (e?.price) {
        prev = e;
        break;
      }
    }
    const change = prev ? p.price - prev.price : 0;
    const changePercent = prev && prev.price > 0 ? (change / prev.price) * 100 : 0;
    live[sym] = { price: p.price, change, changePercent };
  }
  return persistFetchedLiveQuotes(prior, symbols, live);
}

/** Display map for symbols from persisted rows (ignores TTL — last fetch wins until replaced). */
export function buildDisplayMapFromCachedRows(
  symbols: string[],
  rows: Record<string, CachedQuoteRow> = loadQuoteCacheRows(),
): SimulatedPriceMap {
  if (!symbols.length) return {};
  const cacheSim = cacheRowsToSimulatedMap(rows);
  return expandLiveQuotesForRequestedSymbols(symbols, cacheSim as Record<string, LiveQuoteRow>) as SimulatedPriceMap;
}

/**
 * Merge cached + freshly fetched quote maps into one display map (fresh wins on key collision).
 */
export function mergeQuoteDisplayMaps(
  ...maps: SimulatedPriceMap[]
): SimulatedPriceMap {
  return Object.assign({}, ...maps.filter(Boolean));
}
