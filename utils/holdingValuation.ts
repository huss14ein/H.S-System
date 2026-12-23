import type { Holding, TradeCurrency } from '../types';
import { convertBetweenTradeCurrencies, quoteNotionalInBookCurrency, resolveInstrumentCurrencyForQuote } from './currencyMath';
import { AVG_COST_DECIMALS } from './money';
import { lookupLiveQuoteForSymbol } from '../services/finnhubService';
import { isTadawulQuoteSymbol } from '../services/marketQuoteRouting';
import { sanitizeLiveQuoteRow } from '../services/tadawulQuoteSanity';
import { MAX_HOLDING_BOOK_NOTIONAL } from '../services/marketSimulatorHoldingPersist';

function holdingUsesTadawulQuoteSanitize(
    symbol: string,
    bookCurrency: TradeCurrency,
    quoteMap?: Record<string, unknown>,
): boolean {
    if (isTadawulQuoteSymbol(symbol)) return true;
    const s = symbol.trim().toUpperCase();
    if (bookCurrency === 'SAR' && /^[A-Z]{3,6}$/.test(s) && !s.includes('.') && quoteMap) {
        const keys = Object.keys(quoteMap).map((k) => k.toUpperCase());
        // Suffixed alias wins even when expandLiveQuotes also wrote the bare key.
        return keys.some((k) => k === `${s}.SR` || k === `${s}.SA` || k === `${s}.SE`);
    }
    return false;
}

/** Ignore corrupt stored notionals so platform P/L and NW are not driven by bad rows. */
function clampStoredMarketValue(marketValue: number, costValue: number): number {
  if (!Number.isFinite(marketValue) || marketValue <= 0) return marketValue;
  if (marketValue > MAX_HOLDING_BOOK_NOTIONAL) return costValue > 0 ? costValue : 0;
  if (costValue > 0 && marketValue > costValue * 50) return costValue;
  return marketValue;
}

/** Decimal places for per-share / per-unit amounts (avg. cost, price per share, pullback prices). */
export const HOLDING_PER_UNIT_DECIMALS = AVG_COST_DECIMALS;

/**
 * Only `manual_fund` skips live quotes. Legacy types (`equity`, empty, `ticker`) all sync from market.
 */
export function holdingUsesLiveQuote(h: Holding | { holdingType?: string; holding_type?: string }): boolean {
    const t = String(h.holdingType ?? (h as { holding_type?: string }).holding_type ?? 'ticker').trim().toLowerCase();
    return t !== 'manual_fund';
}

/**
 * Market value of one holding in the portfolio's **book currency** (matches Portfolios / Overview).
 * Uses live/simulated price when the holding is quote-backed; otherwise stored value or cost basis.
 */
export type HoldingValueProvenance = 'quote_map' | 'stored_unit' | 'stored_value' | 'cost_fallback' | 'missing';
export type HoldingValueEvidence = { value: number; provenance: HoldingValueProvenance; observedAt: string | null };
/** A stored timestamp is persistence time, not proof of statement verification. No invented staleness window. */
export function holdingMarkCutoffComparison(observedAt: string | null, requestedCutoff: string | null): 'same_cutoff' | 'different_cutoff' | 'unknown' {
    if (!observedAt || !requestedCutoff) return 'unknown';
    const a = Date.parse(observedAt), b = Date.parse(requestedCutoff);
    return Number.isFinite(a) && Number.isFinite(b) ? (a === b ? 'same_cutoff' : 'different_cutoff') : 'unknown';
}

export function holdingValueEvidenceInBookCurrency(
    h: Holding,
    bookCurrency: TradeCurrency,
    simulatedPrices: Record<string, { price?: number; change?: number } | undefined>,
    sarPerUsd: number,
): HoldingValueEvidence {
    const observedAt = h.priceUpdatedAt && Number.isFinite(Date.parse(h.priceUpdatedAt)) ? h.priceUpdatedAt : null;
    const qty = Number(h.quantity || 0);
    const avgCost = Number(h.avgCost || 0);
    // A manual fund's total and unit mark are stored in the portfolio book currency.
    // Do not infer an instrument currency from a non-market symbol.
    if (!holdingUsesLiveQuote(h)) {
        const total = Number(h.currentValue);
        const unit = Number(h.currentPrice);
        const cost = Number.isFinite(qty) && Number.isFinite(avgCost) && qty > 0 && avgCost > 0 ? qty * avgCost : 0;
        const candidate = Number.isFinite(total) && total > 0 ? total
            : Number.isFinite(unit) && unit > 0 && Number.isFinite(qty) && qty > 0 ? qty * unit : 0;
        const safe = clampStoredMarketValue(candidate, cost);
        if (safe > 0 && Number.isFinite(safe)) {
            const provenance = safe !== candidate ? 'cost_fallback' : total > 0 && Number.isFinite(total) ? 'stored_value' : 'stored_unit';
            return {value: safe, provenance, observedAt: provenance === 'cost_fallback' ? null : observedAt};
        }
        // Legacy zero is not a confirmed zero valuation; no statement evidence field exists.
        if (cost > 0 && Number.isFinite(cost)) return {value: cost, provenance: 'cost_fallback', observedAt: null};
        return {value: 0, provenance: 'missing', observedAt: null};
    }
    const symRaw = (h.symbol || '').trim();
    const sym = symRaw.toUpperCase();
    const rawQuote = holdingUsesLiveQuote(h) ? lookupLiveQuoteForSymbol(simulatedPrices, symRaw || sym) : undefined;
    const priceInfo =
        rawQuote && holdingUsesTadawulQuoteSanitize(sym, bookCurrency, simulatedPrices)
            ? sanitizeLiveQuoteRow(sym, rawQuote, {
                  avgCostPerShare: Number.isFinite(avgCost) && avgCost > 0 ? avgCost : undefined,
              })
            : rawQuote;
    if (priceInfo && Number.isFinite(priceInfo.price) && qty > 0) {
        return {value: quoteNotionalInBookCurrency(priceInfo.price as number, qty, sym, bookCurrency, sarPerUsd, simulatedPrices), provenance: (priceInfo.price as number) > 0 ? 'quote_map' : 'missing', observedAt: null};
    }
    /** Trusted unit price last persisted with the mark — same source of truth as share price storage. */
    const storedUnit = Number(h.currentPrice);
    if (Number.isFinite(storedUnit) && storedUnit > 0 && qty > 0) {
        return {value: quoteNotionalInBookCurrency(storedUnit, qty, sym, bookCurrency, sarPerUsd, simulatedPrices), provenance: 'stored_unit', observedAt};
    }
    const rawMarketValue = Number(h.currentValue || 0);
    const marketValue = clampStoredMarketValue(rawMarketValue, Number.isFinite(avgCost) && Number.isFinite(qty) ? avgCost * qty : 0);
    const costValue = Number.isFinite(avgCost) && Number.isFinite(qty) ? avgCost * qty : 0;
    if (marketValue > 0) return {value: marketValue, provenance: marketValue === rawMarketValue ? 'stored_value' : 'cost_fallback', observedAt: marketValue === rawMarketValue ? observedAt : null};
    if (costValue > 0) return {value: costValue, provenance: 'cost_fallback', observedAt: null};
    return {value: 0, provenance: 'missing', observedAt: null};
}

/** Valuation compatibility wrapper; ROI consumers inspect provenance separately. */
export function effectiveHoldingValueInBookCurrency(
    h: Holding,
    bookCurrency: TradeCurrency,
    simulatedPrices: Record<string, { price?: number; change?: number } | undefined>,
    sarPerUsd: number,
): number {
    return holdingValueEvidenceInBookCurrency(h, bookCurrency, simulatedPrices, sarPerUsd).value;
}

/**
 * Best-effort current price per unit, expressed in the portfolio's **book currency**.
 * Mirrors the fallback chain used in aggregates:
 * - live/simulated quote (instrument currency → book currency)
 * - stored market value ÷ qty
 * - avg cost
 */
export function effectiveHoldingUnitPriceInBookCurrency(
    h: Holding,
    bookCurrency: TradeCurrency,
    simulatedPrices: Record<string, { price?: number; change?: number } | undefined>,
    sarPerUsd: number,
): number {
    const qty = Number(h.quantity || 0);
    const avgCost = Number(h.avgCost || 0);
    if (!holdingUsesLiveQuote(h)) {
        // Derived unit mark is indicative only, in book currency, not an official NAV.
        const mark = holdingValueEvidenceInBookCurrency(h, bookCurrency, simulatedPrices, sarPerUsd);
        return qty > 0 && Number.isFinite(qty) ? mark.value / qty : 0;
    }
    const symRaw = (h.symbol || '').trim();
    const sym = symRaw.toUpperCase();

    const rawQuote = holdingUsesLiveQuote(h) ? lookupLiveQuoteForSymbol(simulatedPrices, symRaw || sym) : undefined;
    const priceInfo =
        rawQuote && holdingUsesTadawulQuoteSanitize(sym, bookCurrency, simulatedPrices)
            ? sanitizeLiveQuoteRow(sym, rawQuote, {
                  avgCostPerShare: Number.isFinite(avgCost) && avgCost > 0 ? avgCost : undefined,
              })
            : rawQuote;
    if (priceInfo && Number.isFinite(priceInfo.price) && (priceInfo.price as number) > 0) {
        return convertBetweenTradeCurrencies(
            priceInfo.price as number,
            resolveInstrumentCurrencyForQuote(symRaw || sym, bookCurrency, simulatedPrices),
            bookCurrency,
            sarPerUsd,
        );
    }

    const storedUnit = Number(h.currentPrice);
    if (Number.isFinite(storedUnit) && storedUnit > 0) {
        return convertBetweenTradeCurrencies(
            storedUnit,
            resolveInstrumentCurrencyForQuote(symRaw || sym, bookCurrency, simulatedPrices),
            bookCurrency,
            sarPerUsd,
        );
    }

    const marketValue = Number(h.currentValue || 0);
    if (qty > 0 && Number.isFinite(marketValue) && marketValue > 0) {
        return marketValue / qty;
    }
    if (Number.isFinite(avgCost) && avgCost > 0) return avgCost;
    return 0;
}
