/**
 * Run `supabase functions deploy send-weekly-digest` from the **repo root** so relative imports into
 * `/services` bundle with the app’s shared net-worth math (`digestFinancialData` / `weeklyDigestNetWorthSar`).
 */
import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.91.1";
import { buildFinancialDataForWeeklyDigest } from "../../../services/digestFinancialData.ts";
import { computeWeeklyDigestPersonalNetWorthSar, computeWeeklyDigestInvestmentGrowth } from "../../../services/weeklyDigestNetWorthSar.ts";
import { computeWeeklyDigestPortfolioPnLSar } from "../../../services/portfolioPeriodPnLDigest.ts";
import { financialMonthRange, resolveMonthStartDayFromData } from "../../../utils/financialMonth.ts";
import { computeSalaryInvestmentKpis } from "../../../services/salaryInvestmentKpis.ts";

declare const Deno: {
  env: {
    get(key: string): string | undefined;
  };
};

interface WeeklyDigestPayload {
  userName: string;
  periodEnd: string;
  budgetSummary: {
    totalBudget: number;
    totalSpent: number;
    percentUsed: number;
    overCategories: string[];
  };
  netWorth: number;
  portfolioWeekPnLSar: number;
  portfolioMonthPnLSar: number;
  investmentRoiDisplay?: string;
  netInvestedSar?: number | null;
  presentValueSar?: number;
  investmentGrowthSar?: number | null;
  investmentRoiQuality?: string;
  principalFullyRecovered?: boolean;
  salaryInvestRatePct?: number;
  fundedNotDeployedSar?: number;
  hasSalaryInvestSignal?: boolean;
  alerts: string[];
}

function escapeHtml(s: string): string {
  return String(s)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;');
}

// Email template renderer
function renderEmailTemplate(payload: WeeklyDigestPayload): string {
  const percentUsedColor = payload.budgetSummary.percentUsed > 100 ? '#b91c1c' : '#15803d';
  const safeName = escapeHtml(payload.userName);
  const safePeriodEnd = escapeHtml(payload.periodEnd);
  const safeOverList = payload.budgetSummary.overCategories.map(escapeHtml).join(', ');

  const overCategoriesHtml = payload.budgetSummary.overCategories.length > 0
    ? `<p style="margin: 12px 0 0; font-size: 13px; color: #b91c1c;">Over budget: ${safeOverList}</p>`
    : '';

  const alertsHtml = payload.alerts.length > 0
    ? `
      <section style="margin-bottom: 24px;">
        <h2 style="margin: 0 0 12px; font-size: 14px; font-weight: 600; color: #475569; text-transform: uppercase; letter-spacing: 0.05em;">Alerts</h2>
        <ul style="margin: 0; padding-left: 20px; color: #64748b; font-size: 14px; line-height: 1.6;">
          ${payload.alerts.map((alert) => `<li>${escapeHtml(alert)}</li>`).join('')}
        </ul>
      </section>
    `
    : '';

  return `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <meta http-equiv="Content-Type" content="text/html; charset=utf-8">
  <title>Your weekly Finova summary</title>
</head>
<body style="margin:0; font-family: system-ui, -apple-system, 'Segoe UI', Roboto, sans-serif; background:#f8fafc; padding: 24px; -webkit-font-smoothing: antialiased;">
  <div style="max-width: 560px; margin: 0 auto; background: #ffffff; border-radius: 12px; box-shadow: 0 1px 3px rgba(0,0,0,0.08); overflow: hidden;">
    <div style="background: linear-gradient(135deg, #4f46e5 0%, #7c3aed 100%); color: #ffffff; padding: 24px 24px 28px;">
      <h1 style="margin:0; font-size: 22px; font-weight: 700; letter-spacing: -0.02em;">Weekly summary</h1>
      <p style="margin: 8px 0 0; opacity: 0.95; font-size: 14px;">${safePeriodEnd}</p>
    </div>
    <div style="padding: 24px;">
      <p style="margin: 0 0 20px; color: #334155; font-size: 15px;">Hi ${safeName},</p>
      <p style="margin: 0 0 20px; color: #64748b; font-size: 14px; line-height: 1.5;">Here's your financial snapshot for the past week.</p>
      <section style="margin-bottom: 24px;">
        <h2 style="margin: 0 0 12px; font-size: 14px; font-weight: 600; color: #475569; text-transform: uppercase; letter-spacing: 0.05em;">Budgets</h2>
        <div style="background: #f1f5f9; border-radius: 8px; padding: 16px;">
          <p style="margin: 0 0 4px; font-size: 13px; color: #64748b;">Spent vs budget</p>
          <p style="margin: 0; font-size: 20px; font-weight: 700; color: #0f172a;">${payload.budgetSummary.totalSpent} / ${payload.budgetSummary.totalBudget}</p>
          <p style="margin: 8px 0 0; font-size: 13px; color: ${percentUsedColor};">${payload.budgetSummary.percentUsed}% of budget used</p>
        </div>
        ${overCategoriesHtml}
      </section>
      <section style="margin-bottom: 24px;">
        <h2 style="margin: 0 0 12px; font-size: 14px; font-weight: 600; color: #475569; text-transform: uppercase; letter-spacing: 0.05em;">Net worth</h2>
        <p style="margin: 0; font-size: 20px; font-weight: 700; color: #0f172a;">${payload.netWorth}</p>
      </section>
      <section style="margin-bottom: 24px;">
        <h2 style="margin: 0 0 12px; font-size: 14px; font-weight: 600; color: #475569; text-transform: uppercase; letter-spacing: 0.05em;">Investment growth</h2>
        <p style="margin: 0 0 6px; font-size: 14px; color: #64748b;">ROI after withdrawals: <strong style="color:#0f172a">${escapeHtml(payload.investmentRoiDisplay ?? '—')}</strong></p>
        <p style="margin: 0 0 6px; font-size: 14px; color: #64748b;">Present value: <strong style="color:#0f172a">${payload.presentValueSar ?? 0}</strong> SAR</p>
        <p style="margin: 0 0 6px; font-size: 14px; color: #64748b;">Net invested: <strong style="color:#0f172a">${payload.netInvestedSar == null ? 'N/A' : (payload.investmentRoiQuality === 'estimated' ? '~' : '') + payload.netInvestedSar}</strong> SAR</p>
        <p style="margin: 0; font-size: 14px; color: #64748b;">Growth: <strong style="color:#0f172a">${payload.investmentGrowthSar == null ? 'N/A' : (payload.investmentRoiQuality === 'estimated' ? '~' : '') + payload.investmentGrowthSar}</strong> SAR${payload.principalFullyRecovered ? ' (principal recovered — leftover is profit)' : ''}</p>
        <p style="margin: 8px 0 0; font-size: 12px; color: #94a3b8;">Deposits minus withdrawals (broker-cash reconcile stamps excluded). Stored marks only.</p>
      </section>
      <section style="margin-bottom: 24px;">
        <h2 style="margin: 0 0 12px; font-size: 14px; font-weight: 600; color: #475569; text-transform: uppercase; letter-spacing: 0.05em;">Portfolio P/L</h2>
        <p style="margin: 0 0 6px; font-size: 14px; color: #64748b;">Week (mark-to-market): <strong style="color:#0f172a">${payload.portfolioWeekPnLSar}</strong> SAR</p>
        <p style="margin: 0; font-size: 14px; color: #64748b;">Financial month: <strong style="color:#0f172a">${payload.portfolioMonthPnLSar}</strong> SAR</p>
        <p style="margin: 8px 0 0; font-size: 12px; color: #94a3b8;">Stored marks only — not live quote fetch in email.</p>
      </section>
      ${(payload.hasSalaryInvestSignal || (payload.salaryInvestRatePct ?? 0) > 0 || (payload.fundedNotDeployedSar ?? 0) > 0) ? `
      <section style="margin-bottom: 24px;">
        <h2 style="margin: 0 0 12px; font-size: 14px; font-weight: 600; color: #475569; text-transform: uppercase; letter-spacing: 0.05em;">Salary to investment</h2>
        <p style="margin: 0 0 6px; font-size: 14px; color: #64748b;">Invest rate this financial month: <strong style="color:#0f172a">${(payload.salaryInvestRatePct ?? 0).toFixed(1)}%</strong></p>
        <p style="margin: 0; font-size: 14px; color: #64748b;">Funded not deployed: <strong style="color:#0f172a">${payload.fundedNotDeployedSar ?? 0}</strong> SAR</p>
      </section>` : ''}
      ${alertsHtml}
      <p style="margin: 24px 0 0; font-size: 13px; color: #94a3b8;">You're receiving this because Weekly Email Reports are enabled in Settings. Open the app to see full details.</p>
    </div>
  </div>
</body>
</html>`;
}

/** Align with `services/householdBudgetEngine.monthlyEquivalentFromBudgetLimit` and Budgets page — compare MTD spend to monthly-equivalent caps. */
function monthlyEquivalentFromLimit(limit: number, period?: string): number {
  const n = Number(limit) || 0;
  const p = period ?? 'monthly';
  if (p === 'yearly') return n / 12;
  if (p === 'weekly') return n * (52 / 12);
  if (p === 'daily') return n * (365 / 12);
  return n;
}

// Calculate budget summary from user data (month-to-date to match budget period)
async function calculateBudgetSummary(supabase: any, userId: string, periodEnd: Date): Promise<{
  totalBudget: number;
  totalSpent: number;
  percentUsed: number;
  overCategories: string[];
}> {
  const { data: settingsRow, error: settingsReadError } = await supabase
    .from('settings')
    .select('month_start_day')
    .eq('user_id', userId)
    .maybeSingle();
  if(settingsReadError)throw new Error('Budget settings unavailable');
  const monthStartDay = resolveMonthStartDayFromData({
    settings: { month_start_day: settingsRow?.month_start_day },
  });
  const { key, start } = financialMonthRange(periodEnd, monthStartDay);
  const monthStart = start.toISOString().split('T')[0];
  const monthEnd = periodEnd.toISOString().split('T')[0];
  const ytdStart = `${key.year}-01-01`;

  // Year budgets: month-matched rows + yearly-period rows (often stored as month=1 only).
  const { data: budgetsRaw, error: budgetsReadError } = await supabase
    .from('budgets')
    .select('*')
    .eq('user_id', userId)
    .eq('year', key.year);

  if(budgetsReadError||!Array.isArray(budgetsRaw))throw new Error('Budget history unavailable');
  const isYearlyPeriod = (period: unknown) => {
    const p = String(period ?? '').trim().toLowerCase();
    return p === 'yearly' || p === 'annual' || p === 'annually';
  };
  const budgets = (budgetsRaw || []).filter(
    (b: any) =>
      isYearlyPeriod(b.period) || Number(b.month) === key.month,
  );

  // Month + YTD transactions (YTD needed for yearly-plan overspend gate)
  const [{ data: transactions,error:monthError }, { data: ytdTransactions,error:ytdError }] = await Promise.all([
    supabase
      .from('transactions')
      .select('*')
      .eq('user_id', userId)
      .gte('date', monthStart)
      .lte('date', monthEnd),
    supabase
      .from('transactions')
      .select('*')
      .eq('user_id', userId)
      .gte('date', ytdStart)
      .lte('date', monthEnd),
  ]);

  if(monthError||ytdError||!Array.isArray(transactions)||!Array.isArray(ytdTransactions))throw new Error('Cashflow history unavailable');
  if([...transactions,...ytdTransactions].some((t:any)=>t.status!=='Approved'||t.currency&&t.currency!=='SAR'||String(t.note??'').includes('__FINOVA_SPLITS__')||/refund|reimburse|third.party|principal/i.test(String(t.category??''))))throw new Error('Budget ledger scope held');
  const isInternalTransfer = (t: { category?: string }) => {
    const c = String(t.category ?? '').trim().toLowerCase();
    return c === 'transfer' || c === 'transfers';
  };

  const expenseTx = (transactions || []).filter(
    (t: any) => t.amount < 0 && !isInternalTransfer(t)
  );
  const ytdExpenseTx = (ytdTransactions || []).filter(
    (t: any) => t.amount < 0 && !isInternalTransfer(t)
  );

  const totalBudget = (budgets || []).reduce(
    (sum: number, b: any) => sum + monthlyEquivalentFromLimit(b.limit ?? 0, b.period),
    0
  );
  const totalSpentRaw = expenseTx.reduce((sum: number, t: any) => sum + Math.abs(t.amount || 0), 0);

  // Aggregate by budget_category (maps to budget.category); fallback to category if unset
  const categorySpending = new Map<string, number>();
  expenseTx.forEach((t: any) => {
    const cat = (t.budget_category || t.category || '').trim() || 'Other';
    categorySpending.set(cat, (categorySpending.get(cat) || 0) + Math.abs(t.amount || 0));
  });
  const ytdCategorySpending = new Map<string, number>();
  ytdExpenseTx.forEach((t: any) => {
    const cat = (t.budget_category || t.category || '').trim() || 'Other';
    ytdCategorySpending.set(cat, (ytdCategorySpending.get(cat) || 0) + Math.abs(t.amount || 0));
  });

  const overCategories: string[] = [];
  let lumpyYearlyExcess = 0;
  (budgets || []).forEach((b: any) => {
    const period = String(b.period ?? 'monthly').trim().toLowerCase();
    const spent = categorySpending.get(b.category) || 0;
    // Any yearly-period category (not rent-only): overspend only when YTD > annual limit.
    if (isYearlyPeriod(period)) {
      const annualLimit = Number(b.limit) || 0;
      const ytd = ytdCategorySpending.get(b.category) || 0;
      // Only flag overspend when YTD exceeds the yearly plan (not a lumpy single month).
      if (annualLimit > 0 && ytd > annualLimit) {
        overCategories.push(b.category);
      } else if (annualLimit > 0 && ytd <= annualLimit) {
        const monthEq = annualLimit / 12;
        lumpyYearlyExcess += Math.max(0, spent - monthEq);
      }
      return;
    }
    const monthlyEq = monthlyEquivalentFromLimit(b.limit ?? 0, period);
    if (monthlyEq > 0 && spent > monthlyEq) {
      overCategories.push(b.category);
    }
  });

  const totalSpent = Math.max(0, totalSpentRaw - lumpyYearlyExcess);
  const percentUsed = totalBudget > 0 ? Math.round((totalSpent / totalBudget) * 100) : 0;

  return { totalBudget, totalSpent, percentUsed, overCategories };
}

/** Matches app `CurrencyContext` / `toSAR` default; override via WEEKLY_DIGEST_SAR_PER_USD or SAR_PER_USD. */
const DEFAULT_SAR_PER_USD = 3.75;

function sarPerUsd(): number {
  const n = Number(Deno.env.get('WEEKLY_DIGEST_SAR_PER_USD') ?? Deno.env.get('SAR_PER_USD'));
  return Number.isFinite(n) && n > 0 ? n : DEFAULT_SAR_PER_USD;
}

/**
 * Personal net worth (SAR) — uses the same pipeline as the app:
 * `buildFinancialDataForWeeklyDigest` → `computeWeeklyDigestPersonalNetWorthSar`
 * (`computePersonalNetWorthBreakdownSAR` + FX from `wealth_ultra_config` / env + investment ledger cash).
 */
async function buildUserDigestFinancialData(supabase: any, userId: string): Promise<{
  data: ReturnType<typeof buildFinancialDataForWeeklyDigest>;
  fx: number;
  netWorth: number;
  portfolioWeekPnLSar: number;
  portfolioMonthPnLSar: number;
  salaryInvestRatePct: number;
  fundedNotDeployedSar: number;
  hasSalaryInvestSignal: boolean;
  investmentRoiDisplay: string;
  netInvestedSar: number | null;
  presentValueSar: number;
  investmentGrowthSar: number | null;
  investmentRoiQuality?: string;
  principalFullyRecovered: boolean;
}> {
  const fallbackFx = sarPerUsd();

  const [
    { data: accountsRaw, error: eAcc },
    { data: assetsRaw, error: eAst },
    { data: liabilitiesRaw, error: eLiab },
    { data: portfoliosRaw, error: ePort },
    { data: commodityHoldingsRaw, error: eComm },
    { data: sukukPositionsRaw, error: eSukuk },
    { data: investmentTransactionsRaw, error: eTx },
    { data: investmentCostLotsRaw, error: eLots },
    { data: wealthUltraUser, error: eWuUser },
    { data: wealthUltraGlobal, error: eWuGlobal },
    { data: transactionsRaw, error: eCashTx },
    { data: settingsRaw, error: eSettings },
  ] = await Promise.all([
    supabase.from('accounts').select('*').eq('user_id', userId),
    supabase.from('assets').select('*').eq('user_id', userId),
    supabase.from('liabilities').select('*').eq('user_id', userId),
    supabase.from('investment_portfolios').select('*, holdings(*)').eq('user_id', userId),
    supabase.from('commodity_holdings').select('*').eq('user_id', userId),
    supabase.from('sukuk_positions').select('*').eq('user_id', userId),
    supabase.from('investment_transactions').select('*').eq('user_id', userId),
    supabase.from('investment_cost_lots').select('*').eq('user_id', userId),
    supabase.from('wealth_ultra_config').select('*').eq('user_id', userId).maybeSingle(),
    supabase.from('wealth_ultra_config').select('*').is('user_id', null).limit(1).maybeSingle(),
    // ~7 months of cash txs for salary-invest history (same window as app KPI history).
    supabase
      .from('transactions')
      .select('*')
      .eq('user_id', userId)
      .gte('date', new Date(Date.now() - 220 * 24 * 60 * 60 * 1000).toISOString().slice(0, 10)),
    supabase.from('settings').select('month_start_day, salary_investing_targets').eq('user_id', userId).maybeSingle(),
  ]);

  if(eAcc||eAst||eLiab||ePort||eComm||eSukuk||eTx||eLots||eWuUser||eWuGlobal||eCashTx||eSettings)throw new Error('Digest financial evidence unavailable');
  // Complex or unverified scopes must not be exported as an ordinary cash-only digest.
  if((accountsRaw??[]).some((a:any)=>a.currency!=='SAR'||a.owner)||[assetsRaw,liabilitiesRaw,portfoliosRaw,commodityHoldingsRaw,sukukPositionsRaw,investmentTransactionsRaw,investmentCostLotsRaw].some((rows:any)=>Array.isArray(rows)&&rows.length))throw new Error('Digest financial scope held');
  if((transactionsRaw??[]).some((t:any)=>t.status!=='Approved'||t.currency&&t.currency!=='SAR'||String(t.note??'').includes('__FINOVA_SPLITS__')||/refund|reimburse|third.party|principal/i.test(String(t.category??''))))throw new Error('Digest ledger scope held');
  const settingsForDigest: Record<string, unknown> | null = settingsRaw ? settingsRaw as Record<string, unknown> : null;

  const data = buildFinancialDataForWeeklyDigest({
    accountsRaw: (accountsRaw ?? []) as Record<string, unknown>[],
    assetsRaw: (assetsRaw ?? []) as Record<string, unknown>[],
    liabilitiesRaw: (liabilitiesRaw ?? []) as Record<string, unknown>[],
    portfoliosRaw: (portfoliosRaw ?? []) as Record<string, unknown>[],
    commodityHoldingsRaw: (commodityHoldingsRaw ?? []) as Record<string, unknown>[],
    sukukPositionsRaw: (sukukPositionsRaw ?? []) as Record<string, unknown>[],
    investmentTransactionsRaw: (investmentTransactionsRaw ?? []) as Record<string, unknown>[],
    investmentCostLotsRaw: (investmentCostLotsRaw ?? []) as Record<string, unknown>[],
    transactionsRaw: (transactionsRaw ?? []) as Record<string, unknown>[],
    settingsRaw: settingsForDigest,
    wealthUltraUserRow: wealthUltraUser ? (wealthUltraUser as Record<string, unknown>) : null,
    wealthUltraGlobalRow: wealthUltraGlobal ? (wealthUltraGlobal as Record<string, unknown>) : null,
  });

  const netWorth = computeWeeklyDigestPersonalNetWorthSar(data, fallbackFx);
  const pnl = computeWeeklyDigestPortfolioPnLSar({ data, sarPerUsd: fallbackFx, simulatedPrices: {} });
  const salaryInvestment = computeSalaryInvestmentKpis(data as any, fallbackFx);
  const investmentGrowth = computeWeeklyDigestInvestmentGrowth(data, fallbackFx);
  return {
    data,
    fx: fallbackFx,
    netWorth,
    portfolioWeekPnLSar: pnl.weeklyTotalSar,
    portfolioMonthPnLSar: pnl.monthlyTotalSar,
    salaryInvestRatePct: salaryInvestment?.salaryInvestRatePct ?? 0,
    fundedNotDeployedSar: salaryInvestment?.fundedNotDeployedSar ?? 0,
    hasSalaryInvestSignal: Boolean(salaryInvestment?.hasSalarySignal),
    investmentRoiDisplay: investmentGrowth?.valueDisplay ?? '—',
    netInvestedSar: !investmentGrowth || investmentGrowth.roiQuality === 'incomplete' ? null : Math.round(investmentGrowth.netInvestedSar),
    presentValueSar: Math.round(investmentGrowth?.presentValueSar ?? 0),
    investmentGrowthSar: investmentGrowth?.growthSar == null ? null : Math.round(investmentGrowth.growthSar),
    investmentRoiQuality: investmentGrowth?.roiQuality,
    principalFullyRecovered: investmentGrowth?.principalFullyRecovered === true && investmentGrowth.roiQuality === 'recorded',
  };
}

/** @deprecated use buildUserDigestFinancialData */
async function calculateNetWorth(supabase: any, userId: string): Promise<number> {
  const ctx = await buildUserDigestFinancialData(supabase, userId);
  return ctx.netWorth;
}

type BudgetSummaryRow = {
  totalBudget: number;
  totalSpent: number;
  percentUsed: number;
  overCategories: string[];
};

/** Build alert lines from an already-computed budget summary (avoids duplicate DB queries vs recalculating). */
function getAlerts(budgetSummary: BudgetSummaryRow): string[] {
  const alerts: string[] = [];
  if (budgetSummary.percentUsed > 100) {
    alerts.push(`Budget exceeded by ${budgetSummary.percentUsed - 100}%`);
  }
  if (budgetSummary.overCategories.length > 0) {
    alerts.push(`Over budget in: ${budgetSummary.overCategories.join(', ')}`);
  }
  return alerts;
}

serve(async (req: Request) => {
  if(req.method !== 'POST') return new Response(JSON.stringify({error:'Method not allowed'}),{status:405,headers:{'Content-Type':'application/json',Allow:'POST'}});
  // Security: Require a secret header to prevent unauthorized calls
  const authHeader = req.headers.get('x-weekly-digest-secret');
  const expectedSecret = Deno.env.get('WEEKLY_DIGEST_SECRET');
  
  if (!expectedSecret || authHeader !== expectedSecret) {
    return new Response(
      JSON.stringify({ error: 'Unauthorized' }),
      { status: 401, headers: { 'Content-Type': 'application/json' } }
    );
  }

  try {
    const supabaseUrl = Deno.env.get('SUPABASE_URL');
    const supabaseServiceKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
    const emailApiKey = Deno.env.get('RESEND_API_KEY') || Deno.env.get('SENDGRID_API_KEY');
    const emailFrom = Deno.env.get('EMAIL_FROM') || 'noreply@finova.app';

    if (!supabaseUrl || !supabaseServiceKey) {
      throw new Error('Supabase configuration missing');
    }

    if (!emailApiKey) {
      throw new Error('Email API key (RESEND_API_KEY or SENDGRID_API_KEY) not configured');
    }

    const supabase = createClient(supabaseUrl, supabaseServiceKey);

    // Get all users with email enabled
    const { data: settings, error: settingsError } = await supabase
      .from('settings')
      .select('user_id, enable_emails')
      .eq('enable_emails', true);

    if(settingsError || !Array.isArray(settings)) throw new Error('Digest settings unavailable');
    if (settings.length === 0) {
      return new Response(
        JSON.stringify({ message: 'No users with email enabled', sent: 0 }),
        { status: 200, headers: { 'Content-Type': 'application/json' } }
      );
    }

    const periodEnd = new Date();
    const periodEndStr = periodEnd.toLocaleDateString('en-US', { day: 'numeric', month: 'short', year: 'numeric' });

    let sent = 0;
    let errors = 0;

    for (const setting of settings) {
      // The server period claim is the only permission to send. Old per-user
      // email preference alone cannot restart this scheduler.
      const claimed=await supabase.rpc('claim_service_finova_job',{p_user:setting.user_id,p_job:'weekly_digest'});
      if(claimed.error){errors++;continue;}
      if(claimed.data?.status!=='claimed')continue;
      if(typeof claimed.data.run_id!=='string'){errors++;continue;}
      const runId=claimed.data.run_id;
      let outcome: 'succeeded'|'failed'|'held'='failed';
      let reason='runtime_failure';
      try {
        // Current consolidated investment output is held in the app until all
        // source evidence is certified. The scheduled channel may not bypass it.
        const [investment,source]=await Promise.all([supabase.from('accounts').select('id').eq('user_id',setting.user_id).eq('type','Investment').limit(1),supabase.from('source_native_recovery_reports').select('id').eq('user_id',setting.user_id).limit(1)]);
        if(investment.error||source.error||investment.data?.length||source.data?.length){outcome='held';reason='data_held';continue;}

        // Get user email from auth.users
        const { data: authUser } = await supabase.auth.admin.getUserById(setting.user_id);
        if (!authUser?.user?.email) {
          console.error('Digest recipient unavailable');
          errors++;
          continue;
        }

        const userName = authUser.user.user_metadata?.full_name || authUser.user.email?.split('@')[0] || 'User';
        const userEmail = authUser.user.email;

        // Calculate digest data
        const digestCtx = await buildUserDigestFinancialData(supabase, setting.user_id);
        const budgetSummary = await calculateBudgetSummary(supabase, setting.user_id, periodEnd);
        const alerts = getAlerts(budgetSummary);

        const payload: WeeklyDigestPayload = {
          userName,
          periodEnd: periodEndStr,
          budgetSummary,
          netWorth: digestCtx.netWorth,
          portfolioWeekPnLSar: Math.round(digestCtx.portfolioWeekPnLSar),
          portfolioMonthPnLSar: Math.round(digestCtx.portfolioMonthPnLSar),
          investmentRoiDisplay: digestCtx.investmentRoiDisplay,
          netInvestedSar: digestCtx.netInvestedSar,
          presentValueSar: digestCtx.presentValueSar,
          investmentGrowthSar: digestCtx.investmentGrowthSar,
          investmentRoiQuality: digestCtx.investmentRoiQuality,
          principalFullyRecovered: digestCtx.principalFullyRecovered,
          salaryInvestRatePct: digestCtx.salaryInvestRatePct,
          fundedNotDeployedSar: Math.round(digestCtx.fundedNotDeployedSar),
          hasSalaryInvestSignal: digestCtx.hasSalaryInvestSignal,
          alerts,
        };

        const htmlBody = renderEmailTemplate(payload);

        const [emailPreference,stillEnabled]=await Promise.all([supabase.from('settings').select('enable_emails').eq('user_id',setting.user_id).maybeSingle(),supabase.rpc('finova_service_job_still_enabled',{p_user:setting.user_id,p_run:runId,p_job:'weekly_digest'})]);
        if(emailPreference.error||emailPreference.data?.enable_emails!==true||stillEnabled.error||stillEnabled.data!==true){outcome='held';reason='paused_after_claim';continue;}
        reason='delivery_unknown';
        // Send email via Resend (preferred) or SendGrid
        const emailProvider = Deno.env.get('RESEND_API_KEY') ? 'resend' : 'sendgrid';
        
        if (emailProvider === 'resend') {
          const resendResponse = await fetch('https://api.resend.com/emails', {
            method: 'POST',
            headers: {
              'Authorization': `Bearer ${emailApiKey}`,
              'Content-Type': 'application/json',
            },
            body: JSON.stringify({
              from: emailFrom,
              to: userEmail,
              subject: `Your weekly Finova summary - ${periodEndStr}`,
              html: htmlBody,
            }),
          });

          if (!resendResponse.ok) {
            console.error('Digest delivery not accepted');
            reason='delivery_failed';errors++;
            continue;
          }
        } else {
          // SendGrid
          const sendgridResponse = await fetch('https://api.sendgrid.com/v3/mail/send', {
            method: 'POST',
            headers: {
              'Authorization': `Bearer ${emailApiKey}`,
              'Content-Type': 'application/json',
            },
            body: JSON.stringify({
              personalizations: [{ to: [{ email: userEmail }] }],
              from: { email: emailFrom },
              subject: `Your weekly Finova summary - ${periodEndStr}`,
              content: [{ type: 'text/html', value: htmlBody }],
            }),
          });

          if (!sendgridResponse.ok) {
            console.error('Digest delivery not accepted');
            reason='delivery_failed';errors++;
            continue;
          }
        }

        outcome='succeeded';reason='completed';sent++;
      } catch (error) {
        console.error('Digest processing failed');
        errors++;
      } finally {
        const finish=await supabase.rpc('finish_service_finova_job',{p_user:setting.user_id,p_run:runId,p_job:'weekly_digest',p_status:outcome,p_reason:reason});
        if(finish.error||finish.data!==true){errors++;console.error('Scheduled digest run completion unavailable; claim retained, no automatic retry');}
      }
    }

    return new Response(
      JSON.stringify({ 
        message: errors ? 'Weekly digest incomplete' : 'Weekly digest run finished',
        sent, 
        errors,
        total: settings.length 
      }),
      { status: errors ? 503 : 200, headers: { 'Content-Type': 'application/json' } }
    );
  } catch (error) {
    console.error('Weekly digest unavailable');
    return new Response(
      JSON.stringify({ error: 'Weekly digest unavailable; no automatic retry' }),
      { status: 503, headers: { 'Content-Type': 'application/json' } }
    );
  }
});
