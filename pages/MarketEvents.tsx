import {useAuth} from '../context/AuthContext';
import {usePrivacyMask} from '../context/PrivacyContext';
import {useConsolidatedSourceHold} from '../components/SourceInvestmentAuthorityPanel';
import {getPersonalAccounts,getPersonalInvestments} from '../utils/wealthScope';
import React, { useContext, useEffect, useMemo, useState, useRef } from 'react';
import PageLayout from '../components/PageLayout';
import { DataContext } from '../context/DataContext';
import { getMarketCalendarCached, getMarketCalendarFresh, getMarketHolidays, type MarketCalendarLoadMode } from '../services/finnhubService';
import { getStaticMarketHolidays, getStaticEconomicCalendar } from '../services/staticMarketCalendarService';
import type { Page } from '../types';
// Market Events uses owner-authorized personal holdings, with public events independent of portfolio scope.
import { CalendarDaysIcon } from '../components/icons/CalendarDaysIcon';
import { Bars3Icon } from '../components/icons/Bars3Icon';
import { ChevronLeftIcon } from '../components/icons/ChevronLeftIcon';
import { ChevronRightIcon } from '../components/icons/ChevronRightIcon';
import { toSAR } from '../utils/currencyMath';
import { useCanonicalSpotFx } from '../hooks/useCanonicalFinancialMetrics';
import { resolveInvestmentPortfolioCurrency } from '../utils/investmentPortfolioCurrency';
import { resolveInvestmentTransactionAccountId } from '../utils/investmentLedgerCurrency';
import { getAIMarketEventInsight, formatAiError, translateFinancialInsightToArabic } from '../services/geminiService';
import { useAI } from '../context/AiContext';
import { financialMonthLabel, financialMonthRange, resolveMonthStartDayFromData } from '../utils/financialMonth';

type Impact = 'High' | 'Medium' | 'Low';
type EventCategory = 'Macro' | 'Earnings' | 'Portfolio' | 'Holiday';

interface MarketEventItem {
  id: string;
  date: Date;
  title: string;
  description: string;
  source: string;
  category: EventCategory;
  impact: Impact;
  symbol?: string;
  estimated?: boolean;
}

interface FinnhubCalendarState {
  mode: MarketCalendarLoadMode;
  events: MarketEventItem[];
  cachedAt?: number;
  warnings?: string[];
}

const IMPACT_STYLES: Record<Impact, string> = {
  High: 'bg-red-100 text-red-700 border-red-200',
  Medium: 'bg-amber-100 text-amber-700 border-amber-200',
  Low: 'bg-emerald-100 text-emerald-700 border-emerald-200',
};

const CATEGORY_STYLES: Record<EventCategory, string> = {
  Macro: 'bg-indigo-50 text-indigo-700 border-indigo-200',
  Earnings: 'bg-violet-50 text-violet-700 border-violet-200',
  Portfolio: 'bg-slate-100 text-slate-700 border-slate-300',
  Holiday: 'bg-rose-50 text-rose-700 border-rose-200',
};

const MONTHS_AHEAD = 6;
const REMINDER_KEY = 'market-events-reminders:v2';
const eventKey=(e:MarketEventItem)=>e.id+':'+toLocalDateKey(e.date);

function startOfDay(d: Date): Date {
  return new Date(d.getFullYear(), d.getMonth(), d.getDate());
}

/** Returns YYYY-MM-DD in local time for consistent calendar cell matching. */
function toLocalDateKey(d: Date): string {
  const y = d.getFullYear();
  const m = d.getMonth() + 1;
  const day = d.getDate();
  return `${y}-${String(m).padStart(2, '0')}-${String(day).padStart(2, '0')}`;
}

/** Parse API date string (YYYY-MM-DD or ISO) to local start-of-day so calendar placement is correct in any timezone. */
function parseToLocalDate(dateStr: string): Date {
  if (!dateStr || typeof dateStr !== 'string') return new Date(NaN);
  const trimmed = dateStr.trim();
  const match = /^(\d{4})-(\d{1,2})-(\d{1,2})/.exec(trimmed);
  if (match) {
    const [, y, m, day] = match;
    const year = parseInt(y!, 10);
    const month1 = parseInt(m!, 10);
    const dayNum = parseInt(day!, 10);
    if (
      Number.isFinite(year) &&
      Number.isFinite(month1) &&
      Number.isFinite(dayNum) &&
      month1 >= 1 &&
      month1 <= 12 &&
      dayNum >= 1 &&
      dayNum <= 31
    ) {
      return new Date(year, month1 - 1, dayNum);
    }
    return new Date(NaN);
  }
  const parsed = new Date(trimmed);
  return Number.isFinite(parsed.getTime()) ? startOfDay(parsed) : new Date(NaN);
}

function nthWeekdayOfMonth(year: number, month0: number, weekday: number, n: number): Date {
  const first = new Date(year, month0, 1);
  const delta = (weekday - first.getDay() + 7) % 7;
  const day = 1 + delta + (n - 1) * 7;
  const lastDayOfMonth = new Date(year, month0 + 1, 0).getDate();
  const clampedDay = Math.min(Math.max(1, day), lastDayOfMonth);
  return new Date(year, month0, clampedDay);
}

function lastWeekdayOfMonth(year: number, month0: number, weekday: number): Date {
  const last = new Date(year, month0 + 1, 0);
  const delta = (last.getDay() - weekday + 7) % 7;
  return new Date(year, month0, last.getDate() - delta);
}

function firstWeekdayOfMonth(year: number, month0: number, weekday: number): Date {
  return nthWeekdayOfMonth(year, month0, weekday, 1);
}

function eventPreferenceScore(e: MarketEventItem): number {
  const source = (e.source || '').toLowerCase();
  const sourceScore =
    source.includes('finnhub') ? 4 :
    source.includes('us market calendar') ? 3 :
    source.includes('portfolio timeline') ? 2 :
    source.includes('static') ? 1 : 0;
  const estimatedPenalty = e.estimated ? -1 : 0;
  return sourceScore + estimatedPenalty;
}

function dedupeEvents(items: MarketEventItem[]): MarketEventItem[] {
  const map = new Map<string, MarketEventItem>();
  for (const e of items) {
    const key = `${toLocalDateKey(e.date)}|${e.category}|${(e.symbol ?? '').toUpperCase()}|${e.title.trim().toLowerCase()}`;
    const prev = map.get(key);
    if (!prev || eventPreferenceScore(e) > eventPreferenceScore(prev)) {
      map.set(key, e);
    }
  }
  return Array.from(map.values());
}

function nextEstimatedEarningsDate(base: Date, symbol: string): Date {
  const quarterMonths = [0, 3, 6, 9];
  const nowYear = base.getFullYear();
  const offset = Array.from(symbol).reduce((s, c) => s + c.charCodeAt(0), 0) % 6;
  const day = 17 + offset;

  for (let y = nowYear; y <= nowYear + 1; y++) {
    for (const m of quarterMonths) {
      const candidate = new Date(y, m, day);
      if (candidate >= base) return candidate;
    }
  }
  return new Date(nowYear + 1, 0, day);
}

function addMacroEventsForMonth(year: number, month: number): MarketEventItem[] {
  const events: MarketEventItem[] = [
    {
      id: `nfp-${year}-${month}`,
      date: firstWeekdayOfMonth(year, month, 5),
      title: 'US Nonfarm Payrolls (NFP)',
      description: 'Labor market release often impacts rates, USD, and global equities.',
      source: 'Macro (estimated schedule)',
      category: 'Macro',
      impact: 'High',
      estimated: true,
    },
    {
      id: `cpi-${year}-${month}`,
      date: nthWeekdayOfMonth(year, month, 3, 2),
      title: 'US CPI Inflation Release',
      description: 'Inflation surprise can shift rate expectations and sector leadership.',
      source: 'Macro (estimated schedule)',
      category: 'Macro',
      impact: 'High',
      estimated: true,
    },
    {
      id: `ppi-${year}-${month}`,
      date: nthWeekdayOfMonth(year, month, 4, 2),
      title: 'US PPI Release',
      description: 'Producer prices can lead inflation expectations and bond-equity repricing.',
      source: 'Macro (estimated schedule)',
      category: 'Macro',
      impact: 'Medium',
      estimated: true,
    },
    {
      id: `pmi-${year}-${month}`,
      date: firstWeekdayOfMonth(year, month, 1),
      title: 'Global PMI Wave',
      description: 'Manufacturing/services PMI trend is a fast risk-on / risk-off signal for equities.',
      source: 'Macro (estimated schedule)',
      category: 'Macro',
      impact: 'Medium',
      estimated: true,
    },
    {
      id: `ecb-${year}-${month}`,
      date: nthWeekdayOfMonth(year, month, 4, 2),
      title: 'ECB Rate Decision Window',
      description: 'European policy signals can spill into global rates and risk assets.',
      source: 'Macro (estimated schedule)',
      category: 'Macro',
      impact: 'Medium',
      estimated: true,
    },
    {
      id: `boe-${year}-${month}`,
      date: nthWeekdayOfMonth(year, month, 4, 1),
      title: 'BoE Policy Window',
      description: 'Bank of England decision can influence FX and multinational equity sentiment.',
      source: 'Macro (estimated schedule)',
      category: 'Macro',
      impact: 'Medium',
      estimated: true,
    },
    {
      id: `boj-${year}-${month}`,
      date: nthWeekdayOfMonth(year, month, 2, 3),
      title: 'BoJ Policy Window',
      description: 'Bank of Japan stance can affect global carry, yields, and cross-asset volatility.',
      source: 'Macro (estimated schedule)',
      category: 'Macro',
      impact: 'Medium',
      estimated: true,
    },
    {
      id: `opec-${year}-${month}`,
      date: nthWeekdayOfMonth(year, month, 3, 1),
      title: 'OPEC+ Meeting Window',
      description: 'Energy supply policy can move oil-sensitive equities and inflation expectations.',
      source: 'Macro (estimated schedule)',
      category: 'Macro',
      impact: 'Medium',
      estimated: true,
    },
    {
      id: `usd-gdp-${year}-${month}`,
      date: nthWeekdayOfMonth(year, month, 4, 4),
      title: 'US GDP Release Window',
      description: 'Growth surprise can drive broad market repricing and sector rotation.',
      source: 'Macro (estimated schedule)',
      category: 'Macro',
      impact: 'High',
      estimated: true,
    },
    {
      id: `retail-sales-${year}-${month}`,
      date: nthWeekdayOfMonth(year, month, 2, 2),
      title: 'US Retail Sales',
      description: 'Consumer spending data; impacts growth expectations and sector sentiment.',
      source: 'Macro (estimated schedule)',
      category: 'Macro',
      impact: 'Medium',
      estimated: true,
    },
    {
      id: `ism-mfg-${year}-${month}`,
      date: firstWeekdayOfMonth(year, month, 1),
      title: 'ISM Manufacturing (PMI)',
      description: 'US manufacturing activity; leading indicator for earnings and recession risk.',
      source: 'Macro (estimated schedule)',
      category: 'Macro',
      impact: 'Medium',
      estimated: true,
    },
    {
      id: `opex-${year}-${month}`,
      date: nthWeekdayOfMonth(year, month, 5, 3),
      title: 'Monthly Options Expiration (OpEx)',
      description: 'Expiration flows can create temporary volatility and price pinning effects.',
      source: 'Market structure (estimated schedule)',
      category: 'Macro',
      impact: 'Medium',
      estimated: true,
    },
    {
      id: `month-end-${year}-${month}`,
      date: lastWeekdayOfMonth(year, month, 5),
      title: 'Month-End Rebalancing Window',
      description: 'Institutional rebalancing can affect index-level flows and closing volatility.',
      source: 'Market structure (estimated schedule)',
      category: 'Macro',
      impact: 'Low',
      estimated: true,
    },
  ];

  if ([0, 2, 4, 5, 6, 8, 10, 11].includes(month % 12)) {
    events.push({
      id: `fomc-${year}-${month}`,
      date: nthWeekdayOfMonth(year, month, 3, 3),
      title: 'Federal Reserve (FOMC) Rate Decision',
      description: 'Fed funds rate decision (cuts or hikes); policy statement and dot plot. Major catalyst for US shares and bonds.',
      source: 'Macro (estimated schedule)',
      category: 'Macro',
      impact: 'High',
      estimated: true,
    });
  }

  if ([2, 5, 8, 11].includes(month % 12)) {
    events.push({
      id: `quad-witching-${year}-${month}`,
      date: nthWeekdayOfMonth(year, month, 5, 3),
      title: 'Quarterly Triple/Quad Witching Window',
      description: 'Quarterly derivatives expiry can increase short-term volume and volatility.',
      source: 'Market structure (estimated schedule)',
      category: 'Macro',
      impact: 'High',
      estimated: true,
    });
  }

  return events;
}

const MarketEvents: React.FC<{ setActivePage?: (page: Page) => void }> = ({ setActivePage }) => {
  const { data } = useContext(DataContext)!;
  const auth=useAuth();const {maskSensitive}=usePrivacyMask();const {held:sourceHeld}=useConsolidatedSourceHold();
  const owner=auth?.isAdmin&&!maskSensitive?auth.user?.id??'':'';const aiHeld=!owner||sourceHeld||!data||data.accounts.some(a=>a.currency!=='SAR');
  const scopeKey=owner+':'+aiHeld;const scopeRef=useRef({key:scopeKey,revision:0});if(scopeRef.current.key!==scopeKey)scopeRef.current={key:scopeKey,revision:scopeRef.current.revision+1};
  const monthStartDay = useMemo(() => resolveMonthStartDayFromData(data), [data]);
  const financialMonthBanner = useMemo(() => {
    const { start, end, key } = financialMonthRange(new Date(), monthStartDay);
    return { label: financialMonthLabel(key, monthStartDay), start, end };
  }, [monthStartDay]);
  const { aiActionsEnabled } = useAI();
  const [categoryFilter, setCategoryFilter] = useState<'All' | EventCategory>('All');
  const [impactFilter, setImpactFilter] = useState<'All' | Impact>('All');
  const [searchQuery, setSearchQuery] = useState('');
  const [remindersOnly, setRemindersOnly] = useState(false);
  const [finnhubState, setFinnhubState] = useState<FinnhubCalendarState>({ mode: 'none', events: [], warnings: [] });
  const [holidayEvents, setHolidayEvents] = useState<MarketEventItem[]>([]);
  const [reminderState,setReminderState]=useState<{owner:string;rows:Record<string,true>}>({owner:'',rows:{}});
  const reminders=reminderState.owner===owner?reminderState.rows:{};
  const [includeEstimated, setIncludeEstimated] = useState(false);
  const [viewMode, setViewMode] = useState<'list' | 'calendar'>('calendar');
  const [calendarMonth, setCalendarMonth] = useState(() => new Date(new Date().getFullYear(), new Date().getMonth(), 1));
  const [aiEventId, setAiEventId] = useState<string | null>(null);
  const [aiInsightEn, setAiInsightEn] = useState<string>('');
  const [aiInsightAr, setAiInsightAr] = useState<string | null>(null);
  const [aiLang, setAiLang] = useState<'en' | 'ar'>('en');
  const [aiLoading, setAiLoading] = useState(false);
  const [aiTranslating, setAiTranslating] = useState(false);
  const [aiError, setAiError] = useState<string | null>(null);
  const [aiTranslateError, setAiTranslateError] = useState<string | null>(null);

  const sarPerUsd = useCanonicalSpotFx();
  const investmentAccounts = useMemo(()=>owner?getPersonalAccounts(data).filter(a=>a.type==='Investment'):[],[data,owner]);
  const investmentAccountIds = useMemo(() => new Set(investmentAccounts.map((a) => a.id)), [investmentAccounts]);
  const investmentPortfolios=useMemo(()=>owner?getPersonalInvestments(data):[],[data,owner]);

  const trackedSymbols = useMemo((): string[] => {
    const fromWatchlist = (owner?data?.watchlist??[]:[]).map((w: { symbol?: string }) => w.symbol?.trim().toUpperCase()).filter((s): s is string => Boolean(s));
    const fromHoldings = investmentPortfolios.flatMap((p: { holdings?: { symbol?: string }[] }) =>
      (p.holdings ?? []).map((h: { symbol?: string }) => h.symbol?.trim().toUpperCase()).filter((s): s is string => Boolean(s)),
    );
    return Array.from(new Set([...fromWatchlist, ...fromHoldings]));
  }, [data, investmentPortfolios,owner]);

  useEffect(()=>{
    let rows:Record<string,true>={};
    try{if(owner){const raw=localStorage.getItem(REMINDER_KEY+':'+owner);const parsed=raw?JSON.parse(raw):null;if(parsed&&typeof parsed==='object'&&!Array.isArray(parsed))rows=Object.fromEntries(Object.entries(parsed).filter(([k,v])=>typeof k==='string'&&v===true).map(([k])=>[k,true]));}}catch{}
    setReminderState({owner,rows});setAiEventId(null);setAiInsightEn('');setAiInsightAr(null);setAiError(null);setAiLoading(false);setAiTranslating(false);
  },[owner,scopeKey]);
  useEffect(()=>{if(!owner||reminderState.owner!==owner)return;try{localStorage.setItem(REMINDER_KEY+':'+owner,JSON.stringify(reminderState.rows));}catch{}},[owner,reminderState]);

  useEffect(() => {
    const now = startOfDay(new Date());
    const end = new Date(now.getFullYear(), now.getMonth() + MONTHS_AHEAD, now.getDate());
    /** Local calendar dates — avoid UTC `toISOString()` shifting the Finnhub range vs the on-screen month grid. */
    const from = toLocalDateKey(now);
    const to = toLocalDateKey(end);
    let alive = true;

    Promise.resolve()
      .then(() => getMarketHolidays('US'))
      .catch(() => [] as { date: string; name?: string; status?: string }[])
      .then(async (holidays) => {
        if (!alive) return;
        let fromStatic = false;
        if (!holidays?.length) {
          holidays = await getStaticMarketHolidays();
          fromStatic = true;
        }
        const items: MarketEventItem[] = (holidays ?? []).map((h, idx) => {
          const eventDate = parseToLocalDate(h.date);
          return {
            id: `us-holiday-${h.date}-${idx}-${(h.name || '').replace(/\s+/g, '-')}`,
            date: Number.isFinite(eventDate.getTime()) ? eventDate : new Date(h.date),
            title: h.name || `US Market Holiday (${h.date})`,
            description: `US exchange closed. ${h.status ? `Status: ${h.status}` : ''}`.trim(),
            source: fromStatic ? 'US market calendar (static)' : 'US market calendar',
            category: 'Holiday' as const,
            impact: 'High' as const,
            estimated: false,
          };
        }).filter((e) => Number.isFinite(e.date.getTime()));
        setHolidayEvents(items);
      })
      .catch(() => setHolidayEvents([]));

    function staticEconomicToItems(staticEcon: { date: string; country: string; event: string }[], sourceLabel: string): MarketEventItem[] {
      return staticEcon
        .filter((e) => e.date)
        .map((e, idx) => {
          const title = (e.event || '').trim() || 'Economic Calendar Event';
          const impact: Impact = /(rate|fomc|cpi|inflation|payroll|gdp|employment|pmi)/i.test(title) ? 'High' : 'Medium';
          const eventDate = parseToLocalDate(e.date);
          return {
            id: `static-econ-${e.date}-${idx}-${title}`,
            date: Number.isFinite(eventDate.getTime()) ? eventDate : new Date(e.date),
            title,
            description: `${e.country || 'US'} economic event`,
            source: sourceLabel,
            category: 'Macro' as const,
            impact,
            estimated: false,
          } satisfies MarketEventItem;
        })
        .filter((e) => Number.isFinite(e.date.getTime()));
    }

    getMarketCalendarCached(from, to, trackedSymbols)
      .then(async (result) => {
        if (!alive) return;
        let macro: MarketEventItem[] = result.economic
          .filter((e) => e.date)
          .map((e, idx) => {
            const title = (e.event || '').trim() || 'Economic Calendar Event';
            const impact: Impact = /(rate|fomc|cpi|inflation|payroll|gdp|employment|pmi)/i.test(title) ? 'High' : 'Medium';
            const eventDate = parseToLocalDate(e.date);
            return {
              id: `finnhub-econ-${e.date}-${idx}-${title}`,
              date: Number.isFinite(eventDate.getTime()) ? eventDate : new Date(e.date),
              title,
              description: `${e.country || 'Global'} economic event${e.estimate ? ` • Estimate: ${e.estimate}` : ''}${e.actual ? ` • Actual: ${e.actual}` : ''}`,
              source: result.mode === 'fresh' ? 'Finnhub economic calendar' : 'Finnhub economic calendar (cached)',
              category: 'Macro' as const,
              impact,
              estimated: false,
            } satisfies MarketEventItem;
          });
        if (macro.length === 0) {
          const staticEcon = await getStaticEconomicCalendar(from, to);
          macro = staticEconomicToItems(staticEcon, 'Economic calendar (static)');
        }

        const earnings = result.earnings
          .filter((e) => e.date)
          .map((e) => {
            const eventDate = parseToLocalDate(e.date!);
            return {
              id: `finnhub-earnings-${e.symbol}-${e.date}`,
              date: Number.isFinite(eventDate.getTime()) ? eventDate : new Date(e.date!),
              title: `${e.symbol} earnings (Finnhub)`,
              description: `Quarter ${e.quarter} ${e.year}${e.revenueEstimate != null ? ` • Revenue est: ${e.revenueEstimate}` : ''}`,
              source: result.mode === 'fresh' ? 'Finnhub earnings calendar' : 'Finnhub earnings calendar (cached)',
              category: 'Earnings' as const,
              impact: 'High' as const,
              symbol: e.symbol,
              estimated: false,
            };
          });

        setFinnhubState({ mode: result.mode, cachedAt: result.cachedAt, warnings: result.warnings || [], events: [...macro, ...earnings].filter((e) => Number.isFinite(e.date.getTime())) });

        if (result.mode === 'cache_fresh') {
          getMarketCalendarFresh(from, to, trackedSymbols).then((freshResult) => {
            if (!alive) return;
            let freshMacro: MarketEventItem[] = freshResult.economic
              .filter((e) => e.date)
              .map((e, idx) => {
                const eventDate = parseToLocalDate(e.date);
                return {
                  id: `finnhub-econ-fresh-${e.date}-${idx}-${e.event}`,
                  date: Number.isFinite(eventDate.getTime()) ? eventDate : new Date(e.date),
                  title: (e.event || '').trim() || 'Economic Calendar Event',
                  description: `${e.country || 'Global'} economic event${e.estimate ? ` • Estimate: ${e.estimate}` : ''}${e.actual ? ` • Actual: ${e.actual}` : ''}`,
                  source: 'Finnhub economic calendar',
                  category: 'Macro' as const,
                  impact: /(rate|fomc|cpi|inflation|payroll|gdp|employment|pmi)/i.test(e.event || '') ? 'High' as const : 'Medium' as const,
                  estimated: false,
                };
              });
            if (freshMacro.length === 0) {
              getStaticEconomicCalendar(from, to)
                .then((staticEcon) => {
                  if (!alive) return;
                  freshMacro = staticEconomicToItems(staticEcon, 'Economic calendar (static)');
                  const freshEarnings = freshResult.earnings
                    .filter((e) => e.date)
                    .map((e) => {
                      const eventDate = parseToLocalDate(e.date!);
                      return {
                        id: `finnhub-earnings-fresh-${e.symbol}-${e.date}`,
                        date: Number.isFinite(eventDate.getTime()) ? eventDate : new Date(e.date!),
                        title: `${e.symbol} earnings (Finnhub)`,
                        description: `Quarter ${e.quarter} ${e.year}${e.revenueEstimate != null ? ` • Revenue est: ${e.revenueEstimate}` : ''}`,
                        source: 'Finnhub earnings calendar',
                        category: 'Earnings' as const,
                        impact: 'High' as const,
                        symbol: e.symbol,
                        estimated: false,
                      };
                    });
                  setFinnhubState({
                    mode: 'fresh',
                    cachedAt: freshResult.cachedAt,
                    warnings: freshResult.warnings || [],
                    events: [...freshMacro, ...freshEarnings].filter((e) => Number.isFinite(e.date.getTime())),
                  });
                })
                .catch(() => {
                  if (!alive) return;
                  const macroFromFinnhub = freshResult.economic
                    .filter((e) => e.date)
                    .map((e, idx) => {
                      const eventDate = parseToLocalDate(e.date);
                      return {
                        id: `finnhub-econ-fresh-${e.date}-${idx}-${e.event}`,
                        date: Number.isFinite(eventDate.getTime()) ? eventDate : new Date(e.date),
                        title: (e.event || '').trim() || 'Economic Calendar Event',
                        description: `${e.country || 'Global'} economic event${e.estimate ? ` • Estimate: ${e.estimate}` : ''}${e.actual ? ` • Actual: ${e.actual}` : ''}`,
                        source: 'Finnhub economic calendar',
                        category: 'Macro' as const,
                        impact: /(rate|fomc|cpi|inflation|payroll|gdp|employment|pmi)/i.test(e.event || '') ? 'High' as const : 'Medium' as const,
                        estimated: false,
                      };
                    });
                  const fallbackEarnings = freshResult.earnings
                    .filter((e) => e.date)
                    .map((e) => {
                      const eventDate = parseToLocalDate(e.date!);
                      return {
                        id: `finnhub-earnings-fresh-${e.symbol}-${e.date}`,
                        date: Number.isFinite(eventDate.getTime()) ? eventDate : new Date(e.date!),
                        title: `${e.symbol} earnings (Finnhub)`,
                        description: `Quarter ${e.quarter} ${e.year}${e.revenueEstimate != null ? ` • Revenue est: ${e.revenueEstimate}` : ''}`,
                        source: 'Finnhub earnings calendar',
                        category: 'Earnings' as const,
                        impact: 'High' as const,
                        symbol: e.symbol,
                        estimated: false,
                      };
                    });
                  setFinnhubState({
                    mode: 'fresh',
                    cachedAt: freshResult.cachedAt,
                    warnings: [...(freshResult.warnings || []), 'Static economic calendar fallback failed.'],
                    events: [...macroFromFinnhub, ...fallbackEarnings].filter((e) => Number.isFinite(e.date.getTime())),
                  });
                });
            } else {
              const freshEarnings = freshResult.earnings
                .filter((e) => e.date)
                .map((e) => {
                  const eventDate = parseToLocalDate(e.date!);
                  return {
                    id: `finnhub-earnings-fresh-${e.symbol}-${e.date}`,
                    date: Number.isFinite(eventDate.getTime()) ? eventDate : new Date(e.date!),
                    title: `${e.symbol} earnings (Finnhub)`,
                    description: `Quarter ${e.quarter} ${e.year}${e.revenueEstimate != null ? ` • Revenue est: ${e.revenueEstimate}` : ''}`,
                    source: 'Finnhub earnings calendar',
                    category: 'Earnings' as const,
                    impact: 'High' as const,
                    symbol: e.symbol,
                    estimated: false,
                  };
                });
              setFinnhubState({
                mode: 'fresh',
                cachedAt: freshResult.cachedAt,
                warnings: freshResult.warnings || [],
                events: [...freshMacro, ...freshEarnings].filter((e) => Number.isFinite(e.date.getTime())),
              });
            }
          }).catch(() => {});
        }
      })
      .catch(async () => {
        if (!alive) return;
        const staticEcon = await getStaticEconomicCalendar(from, to);
        const staticMacro = staticEconomicToItems(staticEcon, 'Economic calendar (static)');
        setFinnhubState({
          mode: 'none',
          events: staticMacro,
          warnings: ['Live Finnhub calendar is unavailable. Showing static US economic calendar (FOMC, NFP, CPI). Enable modeled estimates in the filter bar for more events.'],
        });
      });

    return () => { alive = false; };
  }, [trackedSymbols]);

  const events = useMemo(() => {
    const now = startOfDay(new Date());
    const end = new Date(now.getFullYear(), now.getMonth() + MONTHS_AHEAD, now.getDate(), 23, 59, 59, 999);

    const modeledMacro: MarketEventItem[] = [];
    for (let i = 0; i < MONTHS_AHEAD; i++) {
      const d = new Date(now.getFullYear(), now.getMonth() + i, 1);
      modeledMacro.push(...addMacroEventsForMonth(d.getFullYear(), d.getMonth()));
    }

    const modeledSymbolEvents: MarketEventItem[] = trackedSymbols.flatMap((symbol) => {
      const earningsDate = nextEstimatedEarningsDate(now, symbol);
      const agmDate = new Date(earningsDate.getFullYear(), earningsDate.getMonth(), Math.max(1, earningsDate.getDate() - 10));
      return [
        {
          id: `earnings-${symbol}`,
          date: earningsDate,
          title: `${symbol} earnings window`,
          description: 'Estimated earnings period; verify exact date with your broker/exchange calendar.',
          source: 'Symbol model (estimated)',
          category: 'Earnings' as const,
          impact: 'High' as const,
          symbol,
          estimated: true,
        },
        {
          id: `guidance-${symbol}`,
          date: new Date(earningsDate.getFullYear(), earningsDate.getMonth(), Math.min(28, earningsDate.getDate() + 1)),
          title: `${symbol} guidance / call reaction window`,
          description: 'Post-earnings guidance and call commentary can move valuation and momentum.',
          source: 'Symbol model (estimated)',
          category: 'Earnings' as const,
          impact: 'Medium' as const,
          symbol,
          estimated: true,
        },
        {
          id: `agm-${symbol}`,
          date: agmDate,
          title: `${symbol} shareholder meeting window`,
          description: 'Board / shareholder resolutions can impact policy, payouts, and market expectations.',
          source: 'Symbol model (estimated)',
          category: 'Portfolio' as const,
          impact: 'Low' as const,
          symbol,
          estimated: true,
        },
      ];
    });

    const firstBuyBySymbol = new Map<string, Date>();
    (data?.investmentTransactions ?? [])
      .filter((t) => t.type === 'buy' && t.symbol && investmentAccountIds.has(resolveInvestmentTransactionAccountId(t as any, data?.accounts ?? [], data?.investments ?? [])))
      .forEach((t) => {
        const s = t.symbol.trim().toUpperCase();
        const d = new Date(t.date);
        const prev = firstBuyBySymbol.get(s);
        if (!prev || d < prev) firstBuyBySymbol.set(s, d);
      });

    const portfolioEvents: MarketEventItem[] = Array.from(firstBuyBySymbol.entries()).flatMap(([symbol, firstBuy]) => {
      const nextMonthReview = new Date(now.getFullYear(), now.getMonth() + 1, 1);
      const quarterlyReview = new Date(now.getFullYear(), now.getMonth() + 3, 1);
      return [
        {
          id: `review-next-${symbol}`,
          date: nextMonthReview,
          title: `${symbol} monthly position review checkpoint`,
          description: `Position first opened on ${firstBuy.toLocaleDateString()}; review your notes, allocation drift, and risk before next month starts.`,
          source: 'Portfolio timeline',
          category: 'Portfolio',
          impact: 'Medium',
          symbol,
        },
        {
          id: `review-quarter-${symbol}`,
          date: quarterlyReview,
          title: `${symbol} quarterly rebalance window`,
          description: 'Quarterly checkpoint for allocation sizing, concentration risk, and investment idea updates.',
          source: 'Portfolio timeline',
          category: 'Portfolio',
          impact: 'Medium',
          symbol,
        },
      ];
    });

    const allowedSymbols=new Set(trackedSymbols);
    const reliableEvents=[...finnhubState.events.filter(e=>!e.symbol||allowedSymbols.has(e.symbol.trim().toUpperCase())),...holidayEvents,...portfolioEvents];
    const modeledEvents = [...modeledMacro, ...modeledSymbolEvents];

    return dedupeEvents([...reliableEvents, ...(includeEstimated ? modeledEvents : [])])
      .filter((e) => {
        const t = e.date.getTime();
        return t >= now.getTime() && t <= end.getTime();
      })
      .sort((a, b) => a.date.getTime() - b.date.getTime());
  }, [data, trackedSymbols, finnhubState.events, holidayEvents, includeEstimated, investmentAccountIds]);

  const filtered = useMemo(() => {
    const query = searchQuery.trim().toLowerCase();
    return events.filter((e) => {
      if (categoryFilter !== 'All' && e.category !== categoryFilter) return false;
      if (impactFilter !== 'All' && e.impact !== impactFilter) return false;
      if (remindersOnly && !reminders[eventKey(e)]) return false;
      if (!query) return true;
      const haystack = `${e.title} ${e.description} ${e.symbol || ''} ${e.source}`.toLowerCase();
      return haystack.includes(query);
    });
  }, [events, categoryFilter, impactFilter, searchQuery, remindersOnly, reminders]);

  const stats = useMemo(() => {
    const macroCount = filtered.filter((e) => e.category === 'Macro').length;
    const holidayCount = filtered.filter((e) => e.category === 'Holiday').length;
    const symbolCount = filtered.filter((e) => Boolean(e.symbol)).length;
    const highImpact = filtered.filter((e) => e.impact === 'High').length;
    const reminderCount = filtered.filter((e) => reminders[eventKey(e)]).length;
    const today = startOfDay(new Date()).getTime();
    const next7 = filtered.filter((e) => {
      const days = Math.floor((startOfDay(e.date).getTime() - today) / (1000 * 60 * 60 * 24));
      return days >= 0 && days <= 7;
    }).length;
    return { macroCount, holidayCount, symbolCount, highImpact, reminderCount, next7 };
  }, [filtered, reminders]);

  const topFocusEvents = useMemo(() => {
    const scoreImpact: Record<Impact, number> = { High: 3, Medium: 2, Low: 1 };
    return [...filtered]
      .map((event) => {
        const daysUntil = Math.max(0, Math.floor((startOfDay(event.date).getTime() - startOfDay(new Date()).getTime()) / (1000 * 60 * 60 * 24)));
        const urgency = daysUntil <= 1 ? 3 : daysUntil <= 7 ? 2 : 1;
        const personalized = event.symbol ? 1 : 0;
        const reminderBoost = reminders[eventKey(event)] ? 1 : 0;
        const score = scoreImpact[event.impact] * 2 + urgency + personalized + reminderBoost;
        return { event, score, daysUntil };
      })
      .sort((a, b) => b.score - a.score || a.daysUntil - b.daysUntil)
      .slice(0, 5);
  }, [filtered, reminders]);

  const diagnostics = useMemo(() => {
    const warnings: string[] = [];
    if (trackedSymbols.length === 0) warnings.push('No tracked symbols found from Watchlist or investment holdings. Add symbols to improve event relevance.');
    if (finnhubState.mode === 'none') warnings.push('Live market calendar feed is unavailable; static schedule fallback is active.');
    if (finnhubState.mode === 'cache_stale') warnings.push('Using stale cached market calendar snapshot; click refresh prices to sync data.');
    if (events.length === 0) warnings.push('No events available in the next 6 months for current data scope.');
    return warnings;
  }, [trackedSymbols.length, finnhubState.mode, events.length]);

  const aiPortfolioContext = useMemo(() => {
    const holdings = investmentPortfolios.flatMap((p: { holdings?: Array<{ symbol?: string; quantity?: unknown; currentValue?: unknown }> }) => {
      const ccy = resolveInvestmentPortfolioCurrency(p as any);
      return (p.holdings ?? []).map((h: { symbol?: string; quantity?: unknown; currentValue?: unknown }) => ({
        symbol: String(h.symbol ?? '').trim(),
        quantity: Number(h.quantity) || 0,
        currentValue: Math.max(0, toSAR(Number(h.currentValue) || 0, ccy, sarPerUsd)),
      }));
    });
    return {
      holdings: holdings.filter((h) => h.symbol && h.quantity > 0),
      watchlist: (data?.watchlist ?? [])
        .map((w: { symbol?: string }) => (w.symbol ?? '').trim().toUpperCase())
        .filter((s: string) => s.length > 0),
    };
  }, [investmentPortfolios, sarPerUsd, data?.watchlist]);

  const aiTargetEvent = useMemo(() => {
    if (!aiEventId) return topFocusEvents[0]?.event ?? null;
    return filtered.find((e) => e.id === aiEventId) ?? topFocusEvents[0]?.event ?? null;
  }, [aiEventId, filtered, topFocusEvents]);

  const handleGenerateAiInsight = async () => {
    if (!aiTargetEvent||aiHeld||aiTargetEvent.estimated)return;
    const requestScope=scopeRef.current;
    if (!aiActionsEnabled) {
      setAiError('Configure AI to enable market event insights.');
      return;
    }
    setAiLoading(true);
    setAiError(null);
    setAiTranslateError(null);
    setAiInsightEn('');
    setAiInsightAr(null);
    setAiLang('en');
    try {
      const out = await getAIMarketEventInsight(
        {
          id: aiTargetEvent.id,
          title: aiTargetEvent.title,
          description: aiTargetEvent.description,
          category: aiTargetEvent.category,
          impact: aiTargetEvent.impact,
          symbol: aiTargetEvent.symbol,
          date: aiTargetEvent.date.toISOString().slice(0, 10),
        },
        aiPortfolioContext,
      );
      if(scopeRef.current!==requestScope)return;
      setAiInsightEn(`### Insight\n${out.insight}\n\n### Action\n${out.action}\n\n### Relevance\n${out.relevance}`);
    } catch (e) {
      if(scopeRef.current===requestScope)setAiError(formatAiError(e));
    } finally {
      if(scopeRef.current===requestScope)setAiLoading(false);
    }
  };

  const handleAiLangChange = async (lang: 'en' | 'ar') => {
    setAiLang(lang);
    if(aiHeld||lang!=='ar')return;
    if (!aiActionsEnabled) {
      setAiTranslateError('Configure AI to enable Arabic translation.');
      return;
    }
    if (!aiInsightEn || aiInsightAr || aiTranslating) return;
    const requestScope=scopeRef.current;
    setAiTranslating(true);
    setAiTranslateError(null);
    try {
      const ar = await translateFinancialInsightToArabic(aiInsightEn);
      if(scopeRef.current===requestScope)setAiInsightAr(ar);
    } catch (e) {
      if(scopeRef.current===requestScope)setAiTranslateError(formatAiError(e));
    } finally {
      if(scopeRef.current===requestScope)setAiTranslating(false);
    }
  };


  const groupedByMonth = useMemo(() => {
    const map = new Map<string, MarketEventItem[]>();
    filtered.forEach((event) => {
      const key = `${event.date.getFullYear()}-${String(event.date.getMonth() + 1).padStart(2, '0')}`;
      map.set(key, [...(map.get(key) || []), event]);
    });
    return Array.from(map.entries())
      .sort(([a], [b]) => a.localeCompare(b))
      .map(([key, items]) => ({
        key,
        label: new Date(`${key}-01T00:00:00`).toLocaleDateString(undefined, { month: 'long', year: 'numeric' }),
        items,
      }));
  }, [filtered]);

  const eventsByDate = useMemo(() => {
    const map = new Map<string, MarketEventItem[]>();
    filtered.forEach((event) => {
      const key = toLocalDateKey(event.date);
      map.set(key, [...(map.get(key) || []), event]);
    });
    return map;
  }, [filtered]);

  const calendarWeeks = useMemo(() => {
    const y = calendarMonth.getFullYear();
    const m = calendarMonth.getMonth();
    const first = new Date(y, m, 1);
    const last = new Date(y, m + 1, 0);
    const startPad = first.getDay();
    const daysInMonth = last.getDate();
    const cells: { date: Date; dayNum: number; isCurrentMonth: boolean; dateKey: string }[] = [];
    for (let i = 0; i < startPad; i++) {
      const d = new Date(y, m, 1 - (startPad - i));
      cells.push({ date: d, dayNum: d.getDate(), isCurrentMonth: false, dateKey: toLocalDateKey(d) });
    }
    for (let day = 1; day <= daysInMonth; day++) {
      const d = new Date(y, m, day);
      cells.push({ date: d, dayNum: day, isCurrentMonth: true, dateKey: toLocalDateKey(d) });
    }
    const remainder = cells.length % 7;
    const tailPad = remainder === 0 ? 0 : 7 - remainder;
    for (let i = 0; i < tailPad; i++) {
      const d = new Date(y, m, daysInMonth + i + 1);
      cells.push({ date: d, dayNum: d.getDate(), isCurrentMonth: false, dateKey: toLocalDateKey(d) });
    }
    const weeks: typeof cells[] = [];
    for (let w = 0; w < cells.length; w += 7) weeks.push(cells.slice(w, w + 7));
    return weeks;
  }, [calendarMonth]);

  const calendarMonthEventCount = useMemo(() => {
    const y = calendarMonth.getFullYear();
    const m = calendarMonth.getMonth();
    let count = 0;
    eventsByDate.forEach((evs, key) => {
      const [yr, mo] = key.split('-').map(Number);
      if (yr === y && mo === m + 1) count += evs.length;
    });
    return count;
  }, [calendarMonth, eventsByDate]);

  const toggleReminder=(event:MarketEventItem)=>{
    if(!owner||event.estimated||reminderState.owner!==owner)return;
    setReminderState(prev=>{if(prev.owner!==owner)return prev;const rows={...prev.rows};const key=eventKey(event);if(rows[key])delete rows[key];else rows[key]=true;return {owner,rows};});
  };

  const downloadIcs = () => {
    const rows = ['BEGIN:VCALENDAR', 'VERSION:2.0', 'PRODID:-//Finova//Market Events//EN'];
    filtered.slice(0, 500).forEach((event) => {
      const key = toLocalDateKey(event.date);
      const [yyyy, mm, dd] = [key.slice(0, 4), key.slice(5, 7), key.slice(8, 10)];
      rows.push('BEGIN:VEVENT');
      rows.push(`UID:${event.id.replace(/[^a-z0-9_-]/gi,'-')}-${yyyy}${mm}${dd}@finova`);
      rows.push(`DTSTAMP:${yyyy}${mm}${dd}T000000Z`);
      rows.push(`DTSTART;VALUE=DATE:${yyyy}${mm}${dd}`);
      rows.push(`SUMMARY:${event.estimated?'[Estimated] ':''}${event.title.replace(/[,;\n]/g, ' ')}`);
      rows.push(`DESCRIPTION:${(event.description + (event.estimated?' Estimated schedule; confirm official date. ':' ')+'Source: '+event.source).replace(/[,;\n]/g, ' ')}`);
      rows.push('END:VEVENT');
    });
    rows.push('END:VCALENDAR');
    const blob = new Blob([rows.join('\r\n')], { type: 'text/calendar;charset=utf-8' });
    const href = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = href;
    a.download = 'market-events.ics';
    a.click();
    URL.revokeObjectURL(href);
  };

  return (
    <PageLayout
      title="Market Events"
      description="Upcoming market catalysts and personal position-review dates. Tracking is a private device marker, not a scheduled notification. Dividend cash is recorded separately."
    >
      <div className="space-y-6">
        <div className="rounded-xl border border-sky-100 bg-sky-50/90 px-4 py-3 text-sm text-slate-700">
          <span className="font-semibold text-sky-900">Financial month: </span>
          {financialMonthBanner.label}
          <span className="text-slate-500">
            {' '}
            ({financialMonthBanner.start.toLocaleDateString()} – {financialMonthBanner.end.toLocaleDateString()})
          </span>
        </div>
        {/* Filters bar */}
        <div className="section-card">
          <p className="text-xs font-semibold uppercase tracking-wider text-slate-500 mb-4">Filters</p>
          <div className="flex flex-col gap-4 lg:flex-row lg:items-end lg:flex-wrap">
            <div className="flex flex-col gap-1.5">
              <span className="text-xs font-medium text-slate-600">View</span>
              <div className="flex rounded-xl border border-slate-200 bg-slate-50/80 p-0.5 w-fit">
                <button
                  type="button"
                  onClick={() => setViewMode('calendar')}
                  className={`inline-flex items-center gap-2 px-4 py-2.5 text-sm font-medium rounded-lg transition-all ${viewMode === 'calendar' ? 'bg-white text-primary shadow-sm border border-slate-200' : 'text-slate-600 hover:text-slate-800'}`}
                >
                  <CalendarDaysIcon className="h-4 w-4" />
                  Calendar
                </button>
                <button
                  type="button"
                  onClick={() => setViewMode('list')}
                  className={`inline-flex items-center gap-2 px-4 py-2.5 text-sm font-medium rounded-lg transition-all ${viewMode === 'list' ? 'bg-white text-primary shadow-sm border border-slate-200' : 'text-slate-600 hover:text-slate-800'}`}
                >
                  <Bars3Icon className="h-4 w-4" />
                  List
                </button>
              </div>
            </div>
            <div className="flex flex-col gap-1.5 min-w-0 flex-1 lg:max-w-xs">
              <span className="text-xs font-medium text-slate-600">Search</span>
              <input
                value={searchQuery}
                onChange={(e) => setSearchQuery(e.target.value)}
                placeholder="Symbol, event, or source…"
                className="input-base h-10 text-sm"
              />
            </div>
            <div className="flex flex-col gap-1.5">
              <span className="text-xs font-medium text-slate-600">Category</span>
              <select
                className="select-base h-10 text-sm w-full min-w-[140px] lg:w-40"
                value={categoryFilter}
                onChange={(e) => setCategoryFilter(e.target.value as 'All' | EventCategory)}
              >
                <option value="All">All categories</option>
                <option value="Macro">Macro</option>
                <option value="Holiday">Holiday</option>
                <option value="Earnings">Earnings</option>
                <option value="Portfolio">Portfolio</option>
              </select>
            </div>
            <div className="flex flex-col gap-1.5">
              <span className="text-xs font-medium text-slate-600">Impact</span>
              <select
                className="select-base h-10 text-sm w-full min-w-[140px] lg:w-40"
                value={impactFilter}
                onChange={(e) => setImpactFilter(e.target.value as 'All' | Impact)}
              >
                <option value="All">All impact levels</option>
                <option value="High">High</option>
                <option value="Medium">Medium</option>
                <option value="Low">Low</option>
              </select>
            </div>
            <div className="flex flex-wrap items-center gap-6 pt-1">
              <label className="inline-flex items-center gap-3 cursor-pointer group">
                <input
                  type="checkbox"
                  checked={includeEstimated}
                  onChange={(e) => setIncludeEstimated(e.target.checked)}
                  className="w-4 h-4 rounded border-slate-300 text-primary focus:ring-primary"
                />
                <span className="text-sm text-slate-700 group-hover:text-slate-900">Include modeled estimates</span>
              </label>
              <label className="inline-flex items-center gap-3 cursor-pointer group">
                <input
                  type="checkbox"
                  checked={remindersOnly}
                  onChange={(e) => setRemindersOnly(e.target.checked)}
                  className="w-4 h-4 rounded border-slate-300 text-primary focus:ring-primary"
                />
                <span className="text-sm text-slate-700 group-hover:text-slate-900">Tracked events only</span>
              </label>
            </div>
          </div>
        </div>

        {/* Stats summary */}
        <div className="section-card">
          <p className="text-xs font-semibold uppercase tracking-wider text-slate-500 mb-2">Summary</p>
          <p className="text-sm text-slate-600 mb-4">
            Macro (CPI/NFP/FOMC), US market holidays, earnings, and portfolio checkpoints for your holdings/watchlist.
            Dividend cash stays in <strong>Dividend Tracker</strong> + <strong>investment ledger</strong> only (no double counting here).
          </p>
          <div className="grid grid-cols-2 sm:grid-cols-3 lg:grid-cols-6 gap-3">
            <StatCard label="High impact" value={highImpactLabel(stats.highImpact)} />
            <StatCard label="Next 7 days" value={String(stats.next7)} />
            <StatCard label="Macro" value={String(stats.macroCount)} />
            <StatCard label="Holidays" value={String(stats.holidayCount)} />
            <StatCard label="Symbol-linked" value={String(stats.symbolCount)} />
            <StatCard label="Tracked events" value={String(stats.reminderCount)} />
          </div>
        </div>

        {/* Your radar */}
        {topFocusEvents.length > 0 && (
          <div className="section-card">
            <div className="flex flex-col sm:flex-row sm:items-start sm:justify-between gap-3">
              <div className="min-w-0">
                <p className="text-xs font-semibold uppercase tracking-wider text-slate-500">Your radar</p>
                <h3 className="mt-1 text-base font-semibold text-slate-900">Most important upcoming items</h3>
                <p className="mt-1 text-sm text-slate-600">
                  Ranked by impact, urgency, and whether it matches your symbols. Track confirmed events for your review; export the calendar if you want to add them to a calendar app.
                </p>
              </div>
              <div className="flex items-center gap-2 shrink-0">
                <button
                  type="button"
                  className="btn-outline text-xs"
                  onClick={() => setViewMode('list')}
                  title="Switch to the full timeline list"
                >
                  Open full timeline
                </button>
              </div>
            </div>

            <div className="mt-4 grid grid-cols-1 lg:grid-cols-2 gap-3">
              {topFocusEvents.map(({ event, daysUntil }) => (
                <div key={`focus-${event.id}`} className="rounded-2xl border border-slate-200 bg-white p-4 shadow-sm">
                  <div className="flex items-start justify-between gap-3">
                    <div className="min-w-0">
                      <p className="text-xs text-slate-500">
                        {daysUntil === 0 ? 'Today' : daysUntil === 1 ? 'Tomorrow' : `In ${daysUntil} days`} • {event.date.toLocaleDateString()}
                      </p>
                      <h4 className="mt-1 font-semibold text-slate-900 break-words">{event.title}</h4>
                      <p className="mt-1 text-sm text-slate-600">{event.description}</p>
                    </div>
                    <div className="flex flex-col items-end gap-2 shrink-0">
                      <span className={`px-2 py-0.5 rounded-full border text-xs font-semibold ${IMPACT_STYLES[event.impact]}`}>{event.impact}</span>
                      <span className={`px-2 py-0.5 rounded-full border text-[11px] font-medium ${CATEGORY_STYLES[event.category]}`}>{event.category}</span>
                    </div>
                  </div>

                  <div className="mt-3 flex flex-wrap items-center gap-2">
                    {event.symbol && (
                      <span className="inline-flex items-center rounded-full bg-slate-100 border border-slate-200 px-2 py-0.5 text-xs font-semibold text-slate-700">
                        {event.symbol}
                      </span>
                    )}
                    {event.estimated && (
                      <span className="inline-flex items-center rounded-full bg-amber-50 border border-amber-200 px-2 py-0.5 text-xs font-semibold text-amber-800">
                        Estimated
                      </span>
                    )}
                    <span className="text-xs text-slate-500">Source: {event.source}</span>
                  </div>

                  <div className="mt-3 flex flex-wrap items-center gap-2">
                    <button
                      type="button"
                      disabled={!owner||event.estimated} onClick={() => toggleReminder(event)}
                      className={`text-xs px-3 py-1.5 rounded-lg border ${reminders[eventKey(event)] ? 'bg-emerald-50 border-emerald-200 text-emerald-700' : 'bg-white border-slate-200 text-slate-700 hover:bg-slate-50'}`}
                    >
                      {reminders[eventKey(event)] ? 'Tracked' : 'Track event'}
                    </button>
                    {event.symbol && setActivePage && (
                      <button
                        type="button"
                        onClick={() => setActivePage('Investments')}
                        className="text-xs px-3 py-1.5 rounded-lg border border-primary/30 text-primary hover:bg-primary/5"
                        title="Open Investments to review positions"
                      >
                        Review in Investments
                      </button>
                    )}
                  </div>
                </div>
              ))}
            </div>
          </div>
        )}
        {diagnostics.length > 0 && (
          <div className="rounded-xl border border-amber-200 bg-amber-50 p-3 text-sm text-amber-900">
            <p className="font-semibold mb-1">Validation diagnostics</p>
            <ul className="list-disc pl-5 space-y-1 text-xs">
              {diagnostics.map((d) => <li key={d}>{d}</li>)}
            </ul>
          </div>
        )}

        {viewMode === 'calendar' && (
          <div className="rounded-xl border border-slate-200 bg-white overflow-hidden">
            <div className="flex items-center justify-between gap-4 p-4 border-b border-slate-200 bg-slate-50/80">
              <h3 className="text-sm font-semibold text-slate-800">Calendar</h3>
              <div className="flex items-center gap-2">
                <button
                  type="button"
                  onClick={() => setCalendarMonth((prev) => new Date(prev.getFullYear(), prev.getMonth() - 1, 1))}
                  className="p-2 rounded-lg border border-slate-200 bg-white hover:bg-slate-50 text-slate-600"
                  aria-label="Previous month"
                >
                  <ChevronLeftIcon className="h-5 w-5" />
                </button>
                <span className="min-w-[160px] text-center text-sm font-medium text-slate-800">
                  {calendarMonth.toLocaleDateString(undefined, { month: 'long', year: 'numeric' })}
                </span>
                <button
                  type="button"
                  onClick={() => setCalendarMonth((prev) => new Date(prev.getFullYear(), prev.getMonth() + 1, 1))}
                  className="p-2 rounded-lg border border-slate-200 bg-white hover:bg-slate-50 text-slate-600"
                  aria-label="Next month"
                >
                  <ChevronRightIcon className="h-5 w-5" />
                </button>
              </div>
            </div>
            <div className="p-3 overflow-x-auto">
              <table className="w-full border-collapse text-sm" role="grid" aria-label="Market events calendar">
                <thead>
                  <tr>
                    {['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'].map((day) => (
                      <th key={day} className="border border-slate-200 bg-slate-100 py-2 px-1 text-center font-semibold text-slate-700">
                        {day}
                      </th>
                    ))}
                  </tr>
                </thead>
                <tbody>
                  {(() => {
                    const todayKey = toLocalDateKey(startOfDay(new Date()));
                    return calendarWeeks.map((week, wi) => (
                    <tr key={`week-${wi}`}>
                      {week.map((cell) => {
                        const dayEvents = eventsByDate.get(cell.dateKey) || [];
                        const isToday = cell.dateKey === todayKey;
                        return (
                          <td
                            key={cell.dateKey}
                            className={`border border-slate-200 align-top p-1 min-w-[80px] ${cell.isCurrentMonth ? 'bg-white' : 'bg-slate-50/60'} ${isToday ? 'ring-2 ring-primary ring-inset bg-primary/10' : ''}`}
                          >
                            <div className={`text-right text-xs font-medium mb-1 ${cell.isCurrentMonth ? 'text-slate-800' : 'text-slate-400'} ${isToday ? 'font-bold text-primary' : ''}`}>
                              {cell.dayNum}
                            </div>
                            <div className="space-y-1 min-h-[44px]">
                              {dayEvents.slice(0, 3).map((ev) => (
                                <div
                                  key={ev.id}
                                  className={`rounded px-1.5 py-0.5 text-[10px] truncate border ${IMPACT_STYLES[ev.impact]}`}
                                  title={`${ev.title} – ${ev.date.toLocaleDateString()}`}
                                >
                                  {ev.title}
                                </div>
                              ))}
                              {dayEvents.length > 3 && (
                                <div className="text-[10px] text-slate-500 px-1">+{dayEvents.length - 3} more</div>
                              )}
                            </div>
                          </td>
                        );
                      })}
                    </tr>
                  ));
                  })()}
                </tbody>
              </table>
            </div>
            {calendarMonthEventCount === 0 && (
              <p className="p-3 text-center text-sm text-slate-500 border-t border-slate-200">
                No market events in {calendarMonth.toLocaleDateString(undefined, { month: 'long', year: 'numeric' })}. Try another month or enable modeled estimates above.
              </p>
            )}
          </div>
        )}

        <div className="rounded-xl border border-slate-200 bg-white p-4">
          <h3 className="text-sm font-semibold text-slate-800">AI-style focus queue</h3>
          <p className="mt-1 text-xs text-slate-500">Sorted by impact, timing urgency, and portfolio relevance.</p>
          <div className="mt-3 grid grid-cols-1 gap-2 lg:grid-cols-2">
            {topFocusEvents.length === 0 && <p className="text-sm text-slate-500">No focus events for current filters.</p>}
            {topFocusEvents.map(({ event, score, daysUntil }) => (
              <div key={`focus-${event.id}`} className="rounded-lg border border-slate-200 bg-slate-50 p-3">
                <div className="flex items-center justify-between gap-2">
                  <p className="text-sm font-semibold text-slate-800">{event.title}</p>
                  <span className="text-xs text-indigo-700 font-semibold">Priority {score}</span>
                </div>
                <p className="mt-1 text-xs text-slate-600">{daysUntil === 0 ? 'Today' : `In ${daysUntil} day${daysUntil === 1 ? '' : 's'}`} • {event.date.toLocaleDateString()}</p>
              </div>
            ))}
          </div>
        </div>

        <div className="rounded-xl border border-slate-200 bg-white p-4">
          <div className="flex flex-col gap-2 sm:flex-row sm:items-center sm:justify-between">
            <div>
              <h3 className="text-sm font-semibold text-slate-800">AI Market Event Advisor</h3>
              <p className="text-xs text-slate-500">Generate personalized guidance from your holdings/watchlist. After insight loads, use English / العربية.</p>
            </div>
            <button type="button" className="btn-primary text-xs" onClick={handleGenerateAiInsight} disabled={aiLoading||!aiTargetEvent||aiHeld||aiTargetEvent.estimated}>
              {aiLoading ? 'Generating…' : 'Get AI insight'}
            </button>
          </div>
          {aiHeld||aiTargetEvent?.estimated?<p role="status" className="mt-2 text-sm text-amber-800">Personal AI analysis is held without verified portfolio coverage or confirmed event evidence. Public events remain available.</p>:null}
          <div className="mt-3 grid grid-cols-1 lg:grid-cols-[1fr_auto] gap-3 items-end">
            <div>
              <label className="text-xs font-medium text-slate-600">Event for AI analysis</label>
              <select
                className="select-base h-10 text-sm mt-1"
                value={aiTargetEvent?.id ?? ''}
                onChange={(e) => setAiEventId(e.target.value || null)}
              >
                {(topFocusEvents.length ? topFocusEvents.map((x) => x.event) : filtered.slice(0, 10)).map((e) => (
                  <option key={`ai-${e.id}`} value={e.id}>
                    {e.title} ({e.date.toLocaleDateString()})
                  </option>
                ))}
              </select>
            </div>
            <div className="flex gap-2">
              <button
                type="button"
                onClick={() => void handleAiLangChange('en')}
                className={`px-2.5 py-1 text-xs rounded-md border ${aiLang === 'en' ? 'bg-slate-900 text-white border-slate-900' : 'bg-white text-slate-700 border-slate-300'}`}
              >
                English
              </button>
              <button
                type="button"
                onClick={() => void handleAiLangChange('ar')}
                className={`px-2.5 py-1 text-xs rounded-md border ${aiLang === 'ar' ? 'bg-slate-900 text-white border-slate-900' : 'bg-white text-slate-700 border-slate-300'}`}
                disabled={aiTranslating || !aiInsightEn}
                title={!aiActionsEnabled ? 'Configure AI to enable Arabic translation' : 'عرض بالعربية'}
              >
                {aiTranslating ? 'Translating…' : 'العربية'}
              </button>
            </div>
          </div>
          {aiError && <p className="mt-3 text-xs text-rose-700">{aiError}</p>}
          {!aiHeld&&(aiInsightEn || aiInsightAr) && (
            <div className="mt-3 rounded-lg border border-slate-200 bg-slate-50 p-3">
              <div className="text-sm text-slate-800 whitespace-pre-wrap">{aiLang === 'ar' ? (aiInsightAr ?? aiInsightEn) : aiInsightEn}</div>
              {aiLang === 'ar' && aiTranslateError && <p className="mt-2 text-xs text-rose-700">{aiTranslateError}</p>}
            </div>
          )}
        </div>

        <div className="rounded-xl border border-amber-200 bg-amber-50 p-3 text-sm text-amber-800">
          The calendar shows US market holidays, Finnhub economic + earnings, and your portfolio timeline by default. Enable modeled estimates for FOMC, NFP, CPI, and other key US macro dates when API data is limited.
          Included: US exchange holidays, Fed (FOMC) rate decisions, NFP, CPI, PPI, GDP, retail sales, ISM, options expiry, and symbol-linked earnings/dividends. Some dates are estimated; verify critical dates with official sources.
          <div className="mt-1 text-xs text-amber-700">
            Finnhub events are cached locally for 12 hours to avoid requesting the same calendar data every page load and still work in offline mode.
            {finnhubState.mode === 'fresh' && ' Source mode: fresh fetch.'}
            {finnhubState.mode === 'cache_fresh' && ' Source mode: cached snapshot (within 12h).'}
            {finnhubState.mode === 'cache_stale' && ` Source mode: offline fallback from stale cache${finnhubState.cachedAt ? ` (${new Date(finnhubState.cachedAt).toLocaleString()})` : ''}.`}
            {finnhubState.mode === 'none' && ' Source mode: no cached snapshot yet.'}
            {!includeEstimated && ' Modeled estimates are currently hidden for higher accuracy.'}
            {includeEstimated && ' Modeled estimates are enabled (marked as Estimated in event cards).'}
          </div>
          {Array.isArray(finnhubState.warnings) && finnhubState.warnings.length > 0 && (
            <ul className="mt-2 list-disc pl-5 text-xs text-amber-800 space-y-1">
              {finnhubState.warnings.map((w, idx) => <li key={`finnhub-warn-${idx}`}>{w}</li>)}
            </ul>
          )}
        </div>
        <div className="flex justify-end">
          <button type="button" className="btn-outline text-xs" onClick={downloadIcs}>Export filtered calendar (.ics)</button>
        </div>

        {viewMode === 'list' && (
        <div className="space-y-4">
          {groupedByMonth.map((group) => (
            <div key={group.key} className="rounded-xl border border-slate-200 bg-slate-50/60 p-3">
              <h3 className="text-sm font-semibold text-slate-700 mb-3">{group.label}</h3>
              <div className="grid grid-cols-1 xl:grid-cols-2 gap-3">
                {group.items.map((event) => (
                  <div key={event.id} className="rounded-xl border border-slate-200 bg-white p-4 shadow-sm">
                    <div className="flex items-center justify-between gap-3">
                      <h4 className="font-semibold text-slate-800">{event.title}</h4>
                      <span className={`px-2 py-0.5 rounded-full border text-xs font-semibold ${IMPACT_STYLES[event.impact]}`}>{event.impact}</span>
                    </div>
                    <p className="mt-1 text-xs text-slate-600">{event.description}</p>
                    <div className="mt-2 text-xs text-slate-700 bg-slate-50 rounded-lg px-2 py-1.5">
                      <span className="font-medium">Impact:</span> {event.impact === 'High' ? 'Can move markets and your portfolio; consider reducing risk or waiting to trade around this date.' : event.impact === 'Medium' ? 'May affect sector or symbol; watch positions and news.' : 'Lower market impact; optional to plan around.'}
                    </div>
                    <div className="mt-2 flex flex-wrap items-center gap-2 text-xs">
                      <span className={`px-2 py-0.5 rounded-full border ${CATEGORY_STYLES[event.category]}`}>{event.category}</span>
                      <span className="text-slate-500">{event.date.toLocaleDateString()}</span>
                      {event.symbol && <span className="text-slate-700 font-medium">• {event.symbol}</span>}
                      {event.estimated && <span className="text-amber-700">• Estimated</span>}
                      {reminders[eventKey(event)] && <span className="text-emerald-700">• Tracked</span>}
                    </div>
                    <p className="mt-1 text-xs text-slate-500">Source: {event.source}</p>
                    <div className="mt-2">
                      <button type="button" disabled={!owner||event.estimated} onClick={() => toggleReminder(event)} className={`text-xs px-2 py-1 rounded border ${reminders[eventKey(event)] ? 'bg-emerald-50 border-emerald-200 text-emerald-700' : 'bg-white border-slate-200 text-slate-600'}`}>
                        {reminders[eventKey(event)] ? 'Untrack event' : 'Track event'}
                      </button>
                    </div>
                  </div>
                ))}
              </div>
            </div>
          ))}
        </div>
        )}

        {filtered.length === 0 && (
          <div className="rounded-xl border border-slate-200 bg-white p-6 text-center text-slate-500">
            No events found for current filters.
          </div>
        )}
      </div>
    </PageLayout>
  );
};

function highImpactLabel(v: number): string {
  return v > 0 ? String(v) : '0';
}

function StatCard({ label, value }: { label: string; value: string }) {
  return (
    <div className="rounded-xl border border-slate-200 bg-slate-50/80 px-4 py-3">
      <p className="text-xs font-medium text-slate-500 uppercase tracking-wider">{label}</p>
      <p className="mt-0.5 text-lg font-semibold text-slate-800 tabular-nums">{value}</p>
    </div>
  );
}

export default MarketEvents;
