import {exceptionalCashKindLabel,type ExceptionalCashflowBridge} from './exceptionalCashflowBridge';
/**
 * Period Financial Report print HTML — browser Print / Save as PDF (no binary PDF lib).
 */
import type { PeriodFinancialReportModel, SoftSection } from './periodFinancialReportModel';

function esc(s: unknown): string {
  return String(s ?? '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

function money(n: unknown): string {
  if(n==null||n==='')return 'N/A';
  const v = Number(n);
  if (!Number.isFinite(v)) return '—';
  return `${v.toLocaleString('en-SA', { minimumFractionDigits: 2, maximumFractionDigits: 2 })} SAR`;
}

function roiPct(n: unknown, quality: unknown): string {
  return typeof n !== 'number' || !Number.isFinite(n) || quality === 'incomplete' ? 'N/A' : (quality === 'estimated' ? '~' : '') + (n * 100).toFixed(1) + '%';
}

export function reportPercentagePoints(n: unknown): string {
  if(n==null||n==='')return 'N/A';
  const v = Number(n);
  if (!Number.isFinite(v)) return '—';
  return `${v.toFixed(1)}%`;
}

function statusBadge(status: SoftSection<unknown>['status']): string {
  if (status === 'ok') return '<span class="badge ok">OK</span>';
  if (status === 'empty') return '<span class="badge empty">Empty</span>';
  return '<span class="badge err">Error</span>';
}

export function reportSignedBarChart(items:Array<{label:string;value:number}>):string{
 const values=items.filter(x=>typeof x.value==='number'&&Number.isFinite(x.value));
 if(!values.length)return '<p class="muted">No available chart observations.</p>';
 const maximum=Math.max(1,...values.map(x=>Math.abs(x.value)));
 return `<div class="report-bars" role="group" aria-label="Signed values with shared zero baseline">${values.map(x=>{const width=Math.abs(x.value)/maximum*50,left=x.value<0?50-width:50;return `<div class="report-bar-row"><span class="report-bar-label">${esc(x.label)}</span><div class="report-bar-track" aria-hidden="true"><span class="report-zero"></span><span class="report-bar ${x.value<0?'negative':'positive'}" style="left:${left.toFixed(3)}%;width:${width.toFixed(3)}%"></span></div><strong class="num">${money(x.value)}</strong></div>`;}).join('')}</div>`;
}

/** Floating waterfall: each step sits on the prior cumulative baseline. */
function svgWaterfall(
  items: Array<{ label: string; sar: number; cumulative: number }>,
): string {
  if (!items.length) return '<p class="muted">No waterfall data</p>';
  const width = 520;
  const height = 180;
  const values = items.flatMap((it, i) => {
    if (i === items.length - 1) return [it.sar];
    return [it.cumulative, it.cumulative + it.sar];
  });
  const min = Math.min(0, ...values);
  const max = Math.max(0, ...values);
  const span = Math.max(max - min, 1);
  const yScale = (v: number) => height - 28 - ((v - min) / span) * (height - 48);
  const barW = Math.max(18, Math.floor((width - 40) / items.length) - 10);
  const zeroY = yScale(0);
  const bars = items
    .map((it, idx) => {
      const x = 24 + idx * (barW + 10);
      const isTotal = idx === items.length - 1;
      const top = isTotal ? Math.max(it.sar, 0) : Math.max(it.cumulative, it.cumulative + it.sar);
      const bot = isTotal ? Math.min(it.sar, 0) : Math.min(it.cumulative, it.cumulative + it.sar);
      const y1 = yScale(top);
      const y2 = yScale(bot);
      const h = Math.max(2, Math.abs(y2 - y1));
      const fill = isTotal ? '#1d4ed8' : it.sar >= 0 ? '#0f766e' : '#be123c';
      return `<rect x="${x}" y="${Math.min(y1, y2)}" width="${barW}" height="${h}" fill="${fill}" rx="2"/>
        <text x="${x + barW / 2}" y="${height - 8}" text-anchor="middle" class="tick">${esc(it.label).slice(0, 10)}</text>`;
    })
    .join('');
  return `<svg viewBox="0 0 ${width} ${height}" width="100%" role="img">
    <line x1="16" y1="${zeroY}" x2="${width - 8}" y2="${zeroY}" stroke="#cbd5e1" stroke-dasharray="4 3"/>
    ${bars}
  </svg>`;
}

function svgScenarioSparkline(values:number[]):string{
 if(values.length<2||values.some(v=>!Number.isFinite(v)))return '<p class="muted">Insufficient forecast scenario values.</p>';
 const w=520,h=80,min=Math.min(...values),span=Math.max(Math.max(...values)-min,1e-9);
 const pts=values.map((v,i)=>`${(i/(values.length-1)*(w-10)+5).toFixed(2)},${(h-8-(v-min)/span*(h-16)).toFixed(2)}`).join(' ');
 return `<svg viewBox="0 0 ${w} ${h}" width="100%" role="img" aria-label="Hypothetical forecast scenario, not actual wealth"><polyline fill="none" stroke="#1d4ed8" stroke-width="2" points="${pts}"/></svg>`;
}
export function svgObservedSnapshotDots(points:Array<{at:string;netWorthSar:number}>):string{
 const valid=points.filter(p=>Number.isFinite(Date.parse(p.at))&&Number.isFinite(p.netWorthSar)).sort((a,b)=>a.at.localeCompare(b.at));
 if(valid.length<2)return '';
 const w=520,h=100,min=Math.min(...valid.map(p=>p.netWorthSar)),max=Math.max(...valid.map(p=>p.netWorthSar)),span=Math.max(max-min,1e-9),left=Date.parse(valid[0].at),right=Date.parse(valid[valid.length-1].at),time=Math.max(right-left,1);
 const dots=valid.map(p=>{const x=8+(Date.parse(p.at)-left)/time*(w-16),y=h-16-(p.netWorthSar-min)/span*(h-32);return `<circle cx="${x.toFixed(2)}" cy="${y.toFixed(2)}" r="3.5" fill="#1d4ed8"><title>${esc(p.at)} · ${money(p.netWorthSar)}</title></circle>`;}).join('');
 return `<svg viewBox="0 0 ${w} ${h}" width="100%" role="img" aria-label="Recorded wealth observations positioned by date; missing days not interpolated">${dots}</svg>`;
}

function renderSection(s: SoftSection<unknown>): string {
  const body =
    s.status === 'error'
      ? `<p class="err-msg">${esc(s.error)}</p>`
      : s.status === 'empty'
        ? `<p class="muted">No data for this section in the selected window.</p>`
        : renderSectionBody(s);
  return `<section id="${esc(s.id)}" class="sec">
    <h2>${esc(s.title)} ${statusBadge(s.status)}</h2>
    ${body}
  </section>`;
}

function renderSectionBody(s: SoftSection<unknown>): string {
  const d = s.data as Record<string, any>;
  switch (s.id) {
    case '1-executive': {
      const trend = (d.snapshotTrend as Array<{ at: string; netWorthSar: number }>) ?? [];
      return `<p class="muted">Balance-sheet KPIs are <strong>as of today</strong>; period cashflow below is window-scoped. Observed snapshot source: ${esc(d.snapshotSource)}. The change is between recorded endpoints, not an investment return or certified full-window change.</p>
      <div class="grid">
        <div class="card"><div class="k">Net worth (today)</div><div class="v">${money(d.netWorthSar)}</div></div>
        <div class="card"><div class="k">Liquid cash</div><div class="v">${money(d.liquidCashSar)}</div></div>
        <div class="card"><div class="k">This month P&amp;L</div><div class="v">${money(d.monthlyPnLSar)}</div></div>
        <div class="card"><div class="k">Period net cashflow</div><div class="v">${money(d.periodNetCashflowSar)}</div></div>
        <div class="card tone-income"><div class="k">Period income</div><div class="v">${money(d.periodIncomeSar)}</div></div>
        <div class="card tone-expense"><div class="k">Period expenses</div><div class="v">${money(d.periodExpensesSar)}</div></div>
        <div class="card"><div class="k">Investment ROI</div><div class="v">${roiPct(d.investmentRoi, d.roiQuality)}</div></div>
        <div class="card"><div class="k">EF months</div><div class="v">${esc(d.emergencyFundMonths ?? '—')}</div></div>
        <div class="card"><div class="k">Window</div><div class="v small">${esc(d.windowLabel)}</div></div>
        <div class="card"><div class="k">Snapshot Δ</div><div class="v">${money(d.snapshotDeltaSar)}</div></div>
      </div>
      <h3>Snapshot trend</h3>
      ${svgObservedSnapshotDots(trend) || '<p class="muted">Fewer than two eligible recorded observations; no trend inferred.</p>'}
      ${
        trend.length
          ? `<table><thead><tr><th>Date</th><th>Net worth</th></tr></thead><tbody>${trend
              .map((x) => `<tr><td>${esc(x.at)}</td><td class="num">${money(x.netWorthSar)}</td></tr>`)
              .join('')}</tbody></table>`
          : ''
      }`;
    }
    case '2-cashflow': {
      const cur = d.current ?? {};
      const wf = (d.waterfall as Array<{ label: string; sar: number; cumulative: number }>) ?? [];
      const bridge=cur.exceptionalSourceMovements as ExceptionalCashflowBridge|undefined;
      const native=bridge?.lines??[];
      return `<div class="grid">
        <div class="card tone-income"><div class="k">Income</div><div class="v">${money(cur.incomeSar)}</div></div>
        <div class="card tone-expense"><div class="k">Expenses</div><div class="v">${money(cur.expensesSar)}</div></div>
        <div class="card"><div class="k">Ordinary income/expense net including posted SAR merchant credits</div><div class="v">${money(cur.netSar)}</div></div>
        <div class="card"><div class="k">Δ vs prior</div><div class="v">${money(d.deltaNetSar)}</div></div>
      </div>
      <h3>Cashflow waterfall</h3>${svgWaterfall(wf)}
      ${wf.length?`<table><thead><tr><th>Cashflow component</th><th class="num">Amount (SAR)</th></tr></thead><tbody>${wf.map(w=>`<tr><td>${esc(w.label)}</td><td class="num">${money(w.sar)}</td></tr>`).join('')}</tbody></table>`: ''}
      <p class="muted">Transfers (separate, excluded from ordinary net) out ${money(cur.transfersOutSar)} · in ${money(cur.transfersInSar)} · ${esc(cur.txCount)} txs</p>
      <h3>Actual posted-date exceptional account movements (native currencies)</h3><p>Owner-approved postings only, separate from original-cycle budget attribution, outstanding reimbursement, noncash offset and source-only receipts. Card credit reduces liability, not bank cash. No additional earnings or spending recognized.</p>
      ${!bridge||!bridge.complete?'<p class="muted">Native source scope is held or incomplete; do not infer a complete total.</p>':''}
      ${native.length?`<table><thead><tr><th>Movement</th><th>Currency</th><th>Account effect</th><th>Debit</th><th>Credit</th><th>Signed net</th><th>Count</th></tr></thead><tbody>${native.map(x=>`<tr><td>${esc(exceptionalCashKindLabel[x.kind])}</td><td>${esc(x.currency)}</td><td>${x.effect==='cash_account'?'Cash account':'Card liability'}</td><td>${esc(x.debits)}</td><td>${esc(x.credits)}</td><td>${esc(x.net)}</td><td>${esc(x.count)}</td></tr>`).join('')}</tbody></table>`:''}`;
    }
    case '3-budget': {
      const cats = (d.categories as Array<Record<string, unknown>>) ?? [];
      const rows = cats
        .slice(0, 15)
        .map(
          (c) =>
            `<tr><td>${esc(c.category)}</td><td class="num">${money(c.spentSar)}</td><td class="num">${money(c.limitSar)}</td><td class="num">${esc(typeof c.utilizationPct === 'number' ? Number(c.utilizationPct).toFixed(0) : c.utilizationPct ?? '')}%</td></tr>`,
        )
        .join('');
      const drift = (d.driftRows as Array<Record<string, unknown>>) ?? [];
      const driftRows = drift
        .slice(0, 10)
        .map(
          (r) =>
            `<tr><td>${esc(r.category)}</td><td class="num">${money(r.baselineSar)}</td><td class="num">${money(r.currentSar)}</td><td class="num">${esc(Number(r.driftPct).toFixed(0))}%</td></tr>`,
        )
        .join('');
      const insights = (d.insights as Array<{ title?: string; detail?: string }>) ?? [];
      const insightList = insights
        .slice(0, 8)
        .map((i) => `<li><strong>${esc(i.title)}</strong> — ${esc(i.detail)}</li>`)
        .join('');
      return `<p class="muted">Budget engine preset: ${esc(d.analyticsPreset)} · ${esc(d.periodLabel)}</p>
        <table><thead><tr><th>Category</th><th>Spent</th><th>Limit</th><th>Util %</th></tr></thead><tbody>${rows || '<tr><td colspan="4">No categories</td></tr>'}</tbody></table>
        <h3>Budget drift</h3>
        <table><thead><tr><th>Category</th><th>Baseline</th><th>Current</th><th>Drift</th></tr></thead><tbody>${driftRows || '<tr><td colspan="4">No drift rows</td></tr>'}</tbody></table>
        ${insightList ? `<h3>Insights</h3><ul>${insightList}</ul>` : ''}`;
    }
    case '4-portfolio-pnl': {
      const cur = d.current ?? {};
      const rows = ((cur.rows as Array<Record<string, any>>) ?? [])
        .map(
          (r) =>
            `<tr><td>${esc(r.portfolioName)}</td><td class="num">${money(r.window?.totalSar)}</td><td class="num">${money(r.window?.ledgerSar)}</td><td class="num">${money(r.window?.marketEstimateSar)}</td></tr>`,
        )
        .join('');
      const spark=((cur.rows as Array<Record<string,any>>)??[]).flatMap(r=>typeof r.window?.totalSar==='number'&&Number.isFinite(r.window.totalSar)?[{label:String(r.portfolioName??'Portfolio'),value:r.window.totalSar}]:[]);
      return `<div class="grid">
        <div class="card"><div class="k">Total P/L</div><div class="v">${money(cur.totalSar)}</div></div>
        <div class="card"><div class="k">Ledger</div><div class="v">${money(cur.ledgerSar)}</div></div>
        <div class="card"><div class="k">Market est.</div><div class="v">${money(cur.marketEstimateSar)}</div></div>
        <div class="card"><div class="k">Prior total</div><div class="v">${money(d.prior?.totalSar)}</div></div>
      </div>
      ${spark.length ? `<h3>Portfolio P/L by recorded portfolio</h3><p class="muted">Total may include market estimates as labeled in the table above.</p>${reportSignedBarChart(spark)}` : ''}
      <table><thead><tr><th>Portfolio</th><th>Total</th><th>Ledger</th><th>Market</th></tr></thead><tbody>${rows || '<tr><td colspan="4">No portfolios</td></tr>'}</tbody></table>`;
    }
    case '5-holdings-gl': {
      const list = (d as unknown as Array<Record<string, unknown>>) ?? [];
      const rows = list
        .map(
          (h) =>
            `<tr><td>${esc(h.name)}</td><td>${esc(h.symbol)}</td><td class="num">${money(h.valueSar)}</td><td class="num">${money(h.costSar)}</td><td class="num">${money(h.gainSar)}</td></tr>`,
        )
        .join('');
      return `<table><thead><tr><th>Holding</th><th>Symbol</th><th>Value</th><th>Cost</th><th>G/L</th></tr></thead><tbody>${rows || '<tr><td colspan="5">No holdings</td></tr>'}</tbody></table>
      ${reportSignedBarChart(list.slice(0, 8).flatMap(h=>typeof h.gainSar==='number'&&Number.isFinite(h.gainSar)?[{label:String(h.name??h.symbol??'Holding'),value:h.gainSar}]:[]))}`;
    }
    case '6-subscriptions': {
      const plans = (d.plans as Array<Record<string, unknown>>) ?? [];
      const planRows = plans
        .map(
          (p) =>
            `<tr><td>${esc(p.name)}</td><td>${esc(p.status)}</td><td>${esc(p.cadence)}</td><td class="num">${money(p.monthlySar)}</td><td>${esc(p.nextRenewalDate ?? '—')}</td></tr>`,
        )
        .join('');
      return `<div class="grid">
        <div class="card"><div class="k">Heuristic monthly</div><div class="v">${money(d.estimatedMonthlySar)}</div></div>
        <div class="card"><div class="k">Planned monthly (records)</div><div class="v">${money(d.plannedMonthlySar)}</div></div>
        <div class="card"><div class="k">Est. window</div><div class="v">${money(d.estimatedWindowSar)}</div></div>
        <div class="card"><div class="k">Tagged txs</div><div class="v">${esc(d.subscriptionTxCount)}</div></div>
      </div>
      <h3>Subscription records</h3>
      <table><thead><tr><th>Name</th><th>Status</th><th>Cadence</th><th>Monthly</th><th>Next</th></tr></thead><tbody>${planRows || '<tr><td colspan="5">No subscription records</td></tr>'}</tbody></table>`;
    }
    case '7-credit-cards': {
      const cards = (d as unknown as Array<Record<string, unknown>>) ?? [];
      const rows = cards
        .map(
          (c) =>
            `<tr><td>${esc(c.name)}</td><td class="num">${money(c.amountDue)}</td><td class="num">${money(c.purchaseFlow)}</td><td class="num">${money(c.payments)}</td><td class="num">${money(c.refundFlow)}</td><td class="num">${money(c.interestAndFees)}</td></tr>`,
        )
        .join('');
      const chart=cards.slice(0,6).flatMap(c=>typeof c.purchaseFlow==='number'&&Number.isFinite(c.purchaseFlow)?[{label:String(c.name),value:Math.abs(c.purchaseFlow)}]:[]);
      return `<table><thead><tr><th>Card</th><th>Due</th><th>Purchases</th><th>Payments</th><th>Refunds</th><th>Interest/fees</th></tr></thead><tbody>${rows || '<tr><td colspan="6">No credit cards</td></tr>'}</tbody></table>
      ${chart.length ? `<h3>Purchase flow (magnitude)</h3>${reportSignedBarChart(chart)}` : ''}`;
    }
    case '8-installments': {
      const plans = ((d.plans as Array<Record<string, unknown>>) ?? [])
        .map(
          (p) =>
            `<tr><td>${esc(p.name)}</td><td>${esc(p.status)}</td><td class="num">${esc(p.count)}</td><td class="num">${money(p.totalSar)}</td><td>${esc(p.category)}</td></tr>`,
        )
        .join('');
      const rows = ((d.rows as Array<Record<string, unknown>>) ?? [])
        .map((r) => `<tr><td>${esc(r.name)}</td><td class="num">${money(r.amountSar)}</td><td>${esc(r.note)}</td></tr>`)
        .join('');
      return `${d.fetchError ? `<p class="err-msg">${esc(d.fetchError)}</p>` : ''}
        ${d.note ? `<p class="muted">${esc(d.note)}</p>` : ''}
        <div class="grid">
          <div class="card"><div class="k">Due in window</div><div class="v">${money(d.dueInWindowSar)}</div></div>
          <div class="card"><div class="k">Paid in window</div><div class="v">${money(d.paidInWindowSar)}</div></div>
          <div class="card"><div class="k">Linked payments</div><div class="v">${esc(d.linkedPaymentsInWindow ?? 0)}</div></div>
        </div>
        <h3>Plans</h3>
        <table><thead><tr><th>Plan</th><th>Status</th><th>Count</th><th>Total</th><th>Category</th></tr></thead><tbody>${plans || '<tr><td colspan="5">No plans loaded</td></tr>'}</tbody></table>
        <h3>Window schedule / notes</h3>
        <table><thead><tr><th>Name</th><th>Amount</th><th>Note</th></tr></thead><tbody>${rows || '<tr><td colspan="3">None</td></tr>'}</tbody></table>`;
    }
    case '9-household': {
      const months = (d.monthRows as Array<Record<string, unknown>>) ?? [];
      const monthTable = months
        .map(
          (m) =>
            `<tr><td>${esc(m.monthIndex)}</td><td class="num">${money(m.plannedNet)}</td><td class="num">${money(m.incomeActual)}</td><td class="num">${money(m.expenseActual)}</td></tr>`,
        )
        .join('');
      return `<div class="grid">
        <div class="card"><div class="k">Planned net</div><div class="v">${money(d.plannedNetSar)}</div></div>
        <div class="card"><div class="k">Actual net</div><div class="v">${money(d.actualNetSar)}</div></div>
        <div class="card"><div class="k">Δ actual − planned</div><div class="v">${money(d.deltaSar)}</div></div>
        <div class="card"><div class="k">Stress</div><div class="v small">${esc(d.householdStress?.level ?? '—')}</div></div>
        <div class="card"><div class="k">Discipline</div><div class="v">${esc(d.discipline?.score ?? '—')} ${esc(d.discipline?.label ?? '')}</div></div>
      </div>
      <p>${esc(d.managedNote)}</p>
      <h3>Month breakdown</h3>
      <table><thead><tr><th>Month</th><th>Planned net</th><th>Income actual</th><th>Expense actual</th></tr></thead><tbody>${monthTable || '<tr><td colspan="4">No months</td></tr>'}</tbody></table>`;
    }
    case '10-forecast': {
      const vals = ((d.rows as Array<Record<string, number>>) ?? []).map(
        (r) => typeof (r['Net Worth'] ?? r.netWorth)==='number'?Number(r['Net Worth'] ?? r.netWorth):NaN,
      );
      const a = d.assumptions ?? {};
      return `<p class="muted">Assumptions: monthly savings ${money(a.monthlySavingsSar)}, growth ${esc(a.investmentGrowthAnnualPct)}%/yr, ${esc(a.horizonYears)}y · ${esc(a.source)}</p>
      <div class="grid">
        <div class="card"><div class="k">Final NW (12M)</div><div class="v">${money(d.finalNetWorth)}</div></div>
        <div class="card"><div class="k">Final investments</div><div class="v">${money(d.finalInvestmentValue)}</div></div>
      </div>${svgScenarioSparkline(vals)}
      <table><thead><tr><th>Month</th><th>Net worth</th><th>Investments</th></tr></thead><tbody>${
        ((d.rows as Array<Record<string, unknown>>) ?? [])
          .slice(0, 12)
          .map(
            (r) =>
              `<tr><td>${esc(r.name)}</td><td class="num">${money(r['Net Worth'])}</td><td class="num">${money(r['Investment Value'])}</td></tr>`,
          )
          .join('') || '<tr><td colspan="3">No forecast rows</td></tr>'
      }</tbody></table>`;
    }
    case '11-transfers-recon': {
      const reconRows = ((d.reconRows as Array<Record<string, unknown>>) ?? [])
        .map((r) => {
          const key = String(r.key || '');
          const fmt = (v: unknown) =>
            key === 'investmentRoi' || key === 'emergencyFundMonths'
              ? Number(v).toFixed(key === 'investmentRoi' ? 4 : 2)
              : money(v);
          return `<tr><td>${esc(r.label)}</td><td class="num">${fmt(r.dashboardValue)}</td><td class="num">${fmt(r.summaryValue)}</td><td>${r.withinThreshold ? 'OK' : 'Check'}</td></tr>`;
        })
        .join('');
      return `<p class="muted">Transfer flows are window-scoped; Dashboard↔Summary recon is <strong>as of today</strong> (same engine as Wealth Analytics).</p>
      <div class="grid">
        <div class="card"><div class="k">Transfers out</div><div class="v">${money(d.transferOutSar)}</div></div>
        <div class="card"><div class="k">Transfers in</div><div class="v">${money(d.transferInSar)}</div></div>
        <div class="card"><div class="k">Transfer net</div><div class="v">${money(d.transferNetSar)}</div></div>
        <div class="card"><div class="k">Recon</div><div class="v">${d.reconOk ? (d.unavailableCount ? 'Available KPIs aligned; ROI unavailable' : 'Aligned') : `${esc(d.mismatchCount)} mismatch(es)`}</div></div>
      </div>
      <h3>KPI reconciliation</h3>
      <table><thead><tr><th>Metric</th><th>Dashboard</th><th>Summary</th><th>Status</th></tr></thead><tbody>${reconRows || '<tr><td colspan="4">No recon rows</td></tr>'}</tbody></table>`;
    }
    case '12-investment-roi':
      return `<p class="muted">As of today (live quotes).</p><div class="grid">
        <div class="card"><div class="k">ROI</div><div class="v">${roiPct(d.roi,d.roiQuality)}</div></div>
        <div class="card"><div class="k">Exposure</div><div class="v">${money(d.totalExposureSar)}</div></div>
        <div class="card"><div class="k">Net capital</div><div class="v">${money(d.netCapitalSar)}</div></div>
        <div class="card"><div class="k">Capital source</div><div class="v small">${esc(d.capitalSource)}</div></div>
      </div>`;
    case 'orphan-budget-insights': {
      const drift = (d.drift as Array<Record<string, unknown>>) ?? [];
      const insights = (d.insights as Array<{ title?: string; detail?: string }>) ?? [];
      return `<p class="muted">Preset ${esc(d.analyticsPreset)}</p>
        <table><thead><tr><th>Category</th><th>Baseline</th><th>Current</th><th>Drift</th></tr></thead><tbody>${
        drift
          .map(
            (r) =>
              `<tr><td>${esc(r.category)}</td><td class="num">${money(r.baselineSar)}</td><td class="num">${money(r.currentSar)}</td><td class="num">${esc(Number(r.driftPct).toFixed(0))}%</td></tr>`,
          )
          .join('') || '<tr><td colspan="4">None</td></tr>'
      }</tbody></table>
        <ul>${insights.map((i) => `<li><strong>${esc(i.title)}</strong> — ${esc(i.detail)}</li>`).join('')}</ul>`;
    }
    case 'orphan-live-nw':
      return `<div class="grid">
        <div class="card"><div class="k">Live net worth</div><div class="v">${money(d.netWorth)}</div></div>
        <div class="card"><div class="k">Cash</div><div class="v">${money(d.buckets?.cash)}</div></div>
        <div class="card"><div class="k">Investments</div><div class="v">${money(d.buckets?.investments)}</div></div>
        <div class="card"><div class="k">Liabilities</div><div class="v">${money(d.buckets?.liabilities)}</div></div>
      </div>`;
    case 'orphan-ef':
      return `<div class="grid">
        <div class="card"><div class="k">Months covered</div><div class="v">${esc(d?.monthsCovered ?? '—')}</div></div>
        <div class="card"><div class="k">Target months</div><div class="v">${esc(d?.targetMonths ?? '—')}</div></div>
        <div class="card"><div class="k">Status</div><div class="v">${esc(d?.status ?? '—')}</div></div>
        <div class="card"><div class="k">Shortfall</div><div class="v">${money(d?.shortfall)}</div></div>
      </div>`;
    case 'orphan-pti-payoff': {
      const rows = ((d.payoffOrder as Array<Record<string, unknown>>) ?? [])
        .map(
          (r) =>
            `<tr><td>${esc(r.name)}</td><td>${esc(r.type)}</td><td class="num">${money(r.amount)}</td><td class="num">${esc(r.interestRate ?? '—')}</td><td class="num">${money(r.monthlyPaymentEst)}</td></tr>`,
        )
        .join('');
      return `<div class="grid">
        <div class="card"><div class="k">PTI</div><div class="v">${d.ptiPct == null ? '—' : `${Number(d.ptiPct).toFixed(1)}%`}</div></div>
        <div class="card"><div class="k">Stress</div><div class="v">${esc(d.stressLabel)}${d.stressScore==null?'':` (${esc(d.stressScore)})`}</div></div>
        <div class="card"><div class="k">Avg monthly income</div><div class="v">${money(d.avgMonthlyIncomeSar)}</div></div>
        <div class="card"><div class="k">Salary detected</div><div class="v">${d.salaryDetected ? money(d.salaryEstimateSar) : 'No'}</div></div>
      </div>
      <p class="muted">${esc(d.note)}</p>
      <table><thead><tr><th>Liability</th><th>Type</th><th>Amount</th><th>Rate</th><th>Recorded min. payment</th></tr></thead><tbody>${rows || '<tr><td colspan="5">None</td></tr>'}</tbody></table>`;
    }
    case 'orphan-salary':
      return `<div class="grid">
        <div class="card"><div class="k">Monthly income</div><div class="v">${money(d.monthlyIncome)}</div></div>
        <div class="card"><div class="k">Monthly P&amp;L</div><div class="v">${money(d.monthlyPnL)}</div></div>
        <div class="card"><div class="k">Savings rate</div><div class="v">${reportPercentagePoints(d.savingsRate)}</div></div>
        <div class="card"><div class="k">Salary detect</div><div class="v small">${d.salaryDetected ? money(d.salaryEstimateSar) : esc(d.salaryLabel)}</div></div>
        <div class="card"><div class="k">Salary→invest rate</div><div class="v">${d.salaryInvestRatePct == null ? '—' : `${Number(d.salaryInvestRatePct).toFixed(1)}%`}</div></div>
        <div class="card"><div class="k">Invested from salary</div><div class="v">${money(d.investedFromSalarySarMonth)}</div></div>
        <div class="card"><div class="k">Funded not deployed</div><div class="v">${money(d.fundedNotDeployedSar)}</div></div>
      </div>`;
    case 'appendix-inventory': {
      const platforms = ((d.platforms as Array<Record<string, unknown>>) ?? [])
        .map((p) => `<tr><td>${esc(p.name)}</td><td class="num">${money(p.cashTotalSar ?? p.cashSar)}</td></tr>`)
        .join('');
      const holdings = ((d.holdings as Array<Record<string, unknown>>) ?? [])
        .slice(0, 25)
        .map(
          (h) =>
            `<tr><td>${esc(h.symbol)}</td><td>${esc(h.name)}</td><td class="num">${money(h.currentValueSar ?? h.currentValue)}</td><td class="num">${money(h.gainLoss)}</td></tr>`,
        )
        .join('');
      const assets = ((d.assets as Array<Record<string, unknown>>) ?? [])
        .map((a) => `<tr><td>${esc(a.name)}</td><td>${esc(a.type)}</td><td class="num">${money(a.value)}</td></tr>`)
        .join('');
      const liabs = ((d.liabilities as Array<Record<string, unknown>>) ?? [])
        .map(
          (l) =>
            `<tr><td>${esc(l.name)}</td><td>${esc(l.type)}</td><td class="num">${money(l.amount)}</td><td>${esc(l.status)}</td></tr>`,
        )
        .join('');
      const inv = d.investmentSummary ?? {};
      return `<p class="muted">As-of-today inventory appendix.</p>
        <div class="grid">
          <div class="card"><div class="k">Platforms</div><div class="v">${esc(inv.platformCount ?? '—')}</div></div>
          <div class="card"><div class="k">Portfolios</div><div class="v">${esc(inv.portfolioCount ?? '—')}</div></div>
          <div class="card"><div class="k">Holdings</div><div class="v">${esc(inv.holdingCount ?? '—')}</div></div>
          <div class="card"><div class="k">Holdings value</div><div class="v">${money(inv.holdingsValueSar)}</div></div>
        </div>
        <h3>Platforms</h3>
        <table><thead><tr><th>Name</th><th>Cash</th></tr></thead><tbody>${platforms || '<tr><td colspan="2">None</td></tr>'}</tbody></table>
        <h3>Holdings</h3>
        <table><thead><tr><th>Symbol</th><th>Name</th><th>Value</th><th>G/L</th></tr></thead><tbody>${holdings || '<tr><td colspan="4">None</td></tr>'}</tbody></table>
        <h3>Assets</h3>
        <table><thead><tr><th>Name</th><th>Type</th><th>Value</th></tr></thead><tbody>${assets || '<tr><td colspan="3">None</td></tr>'}</tbody></table>
        <h3>Liabilities</h3>
        <table><thead><tr><th>Name</th><th>Type</th><th>Amount</th><th>Status</th></tr></thead><tbody>${liabs || '<tr><td colspan="4">None</td></tr>'}</tbody></table>`;
    }
    default:
      return `<pre class="json">${esc(JSON.stringify(d, null, 2).slice(0, 4000))}</pre>`;
  }
}

const PRINT_CSS = `
  :root { color-scheme: light; }
  body { font-family: "Segoe UI", system-ui, sans-serif; color: #0f172a; margin: 24px auto; padding: 0 24px; max-width: 1040px; line-height: 1.5; }
  * { box-sizing: border-box; }
  .report-header { border-top: 5px solid #2563eb; padding: 15px 0 5px; border-bottom: 1px solid #dbeafe; }
  .eyebrow { color: #1d4ed8; font-size: 10px; font-weight: 800; letter-spacing: .14em; text-transform: uppercase; }
  h1 { font-size: 1.6rem; margin: 0 0 0.25rem; }
  h2 { font-size: 1.15rem; margin: 1.4rem 0 0.5rem; border-bottom: 1px solid #bfdbfe; color: #1e3a8a; padding-bottom: 0.25rem; break-after: avoid; }
  h3 { font-size: 0.95rem; margin: 0.75rem 0 0.35rem; break-after:avoid; }
  svg { display:block; max-height:155px; margin:6px auto; break-inside:avoid; }
  .meta { color: #64748b; font-size: 0.85rem; margin-bottom: 1rem; }
  .toc { background: #eff6ff; border: 1px solid #bfdbfe; border-radius: 10px; padding: 12px 16px; margin: 12px 0 20px; }
  .toc a { color: #1d4ed8; text-decoration: none; margin-right: 12px; display: inline-block; margin-bottom: 4px; }
  .grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(min(100%, 145px), 1fr)); gap: 10px; margin: 8px 0 12px; }
  .card { border: 1px solid #dbeafe; border-top: 3px solid #0ea5e9; border-radius: 10px; padding: 10px 12px; background: #f8fbff; break-inside: avoid; min-width: 0; }
  .card.tone-income { border-top-color: #15803d; background:#f0fdf4; }
  .card.tone-expense { border-top-color: #be123c; background:#fff1f2; }
  .card.tone-held { border-top-color: #b45309; background:#fffbeb; }
  .k { font-size: 0.7rem; text-transform: uppercase; letter-spacing: 0.04em; color: #64748b; }
  .v { font-size: 1.05rem; font-weight: 700; margin-top: 2px; font-variant-numeric: tabular-nums; overflow-wrap: anywhere; }
  .v.small { font-size: 0.85rem; font-weight: 500; }
  table { width: 100%; border-collapse: collapse; font-size: 0.85rem; margin: 8px 0 12px; }
  th, td { border-bottom: 1px solid #e2e8f0; padding: 6px 8px; text-align: left; }
  th { font-size: 0.7rem; text-transform: uppercase; color: #1e3a8a; background:#eaf2ff; }
  td { overflow-wrap: anywhere; }
  tr:nth-child(even) { background:#f8fafc; }
  thead { display:table-header-group; }
  tr { break-inside:avoid; }
  .num { text-align: right; font-variant-numeric: tabular-nums; }
  .badge { font-size: 0.65rem; padding: 2px 6px; border-radius: 999px; margin-left: 6px; }
  .badge.ok { background: #ccfbf1; color: #0f766e; }
  .badge.empty { background: #f1f5f9; color: #64748b; }
  .badge.err { background: #ffe4e6; color: #be123c; }
  .muted { color: #64748b; font-size: 0.85rem; }
  .err-msg { color: #be123c; }
  .json { background: #f8fafc; padding: 8px; overflow: auto; font-size: 0.75rem; max-height: 220px; }
  .tick { font-size: 9px; fill: #64748b; }
  .report-bars { border:1px solid #dbeafe;border-radius:8px;padding:8px;margin:10px 0; }
  .report-bar-row { display:grid;grid-template-columns:minmax(0,35fr) minmax(0,38fr) minmax(0,27fr);align-items:center;gap:4px;padding:5px 0;break-inside:avoid;font-size:11px; }
  .report-bar-label,.report-bar-row strong { overflow-wrap:anywhere;min-width:0; }
  .report-bar-track { height:16px;position:relative;background:#f8fafc;border-radius:3px; }
  .report-zero { position:absolute;left:50%;height:100%;border-left:1px solid #94a3b8; }
  .report-bar { position:absolute;height:100%;border-radius:3px; }
  .report-bar.positive { background:#0f766e; } .report-bar.negative { background:#be123c; }
  @media screen and (max-width:480px){.report-bar-row{grid-template-columns:minmax(0,1fr) minmax(0,1fr)}.report-bar-label{grid-column:1/-1}}
  .actions { margin-top: 1.5rem; font-size: 0.85rem; }
  @page { size:A4; margin:12mm; }
  @media print {
    body { margin: 0; padding: 0; max-width:none; -webkit-print-color-adjust:exact; print-color-adjust:exact; }
    .toc a { color: inherit; }
    .sec { break-inside: auto; }
  }
`;

export function generatePeriodFinancialReportHtml(model: PeriodFinancialReportModel): string {
  const toc = model.sections
    .map((s) => `<a href="#${esc(s.id)}">${esc(s.title.replace(/^\d+\.\s*/, ''))}</a>`)
    .join('');
  const body = model.sections.map(renderSection).join('\n');
  const actions = model.liveActions
    .map((a) => `<li>${esc(a.label)} → ${esc(a.page)}${a.action ? ` (${esc(a.action)})` : ''}</li>`)
    .join('');

  return `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <title>Period Financial Report — ${esc(model.twin.current.label)}</title>
  <style>${PRINT_CSS}</style>
</head>
<body>
  <header class="report-header"><div class="eyebrow">FINOVA · FINANCIAL REPORTS</div><h1>Period Financial Report</h1>
  <p class="meta">
    ${esc(model.twin.current.label)} · Prior twin: ${esc(model.twin.prior.label)} · Generated ${esc(model.generatedAtIso)}
    · FM keys: ${esc(model.twin.current.finKeys.length)}
  </p></header>
  <nav class="toc" aria-label="Table of contents"><strong>Contents</strong><br/>${toc}</nav>
  ${body}
  <div class="actions">
    <h2>Live cross-engine actions</h2>
    <ul>${actions}</ul>
    <p class="muted">Use browser Print → Save as PDF. This report does not embed a binary PDF library.</p>
  </div>
</body>
</html>`;
}
