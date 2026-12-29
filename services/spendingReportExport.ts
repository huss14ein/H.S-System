import type { ExpenseBudgetAnalysisModel } from './expenseBudgetAnalysisModel';
import { openHtmlForPrint } from './reportingEngine';

/** CSV export for Wealth & spending brief (SAR). */
export function buildSpendingBriefCsv(model: ExpenseBudgetAnalysisModel): string {
  const lines: string[] = [
    'Wealth & spending brief (SAR)',
    `Period,${model.periodLabel}`,
    `Scope,${model.scope}`,
    '',
    'Metric,Value (SAR)',
    `Spent MTD,${model.summary.expenseSar.toFixed(2)}`,
    `Budget envelope,${model.summary.budgetedSar.toFixed(2)}`,
    `Variance,${model.summary.budgetVarianceSar.toFixed(2)}`,
    `Savings rate %,${model.summary.savingsRatePct?.toFixed(1) ?? ''}`,
    `Categorized %,${model.summary.categorizedSharePct.toFixed(1)}`,
    '',
    'Category,Spent (SAR),Budget (SAR),Utilization %',
  ];
  for (const row of model.categories) {
    lines.push(
      `${csvEscape(row.category)},${row.spentSar.toFixed(2)},${row.limitSar.toFixed(2)},${row.utilizationPct.toFixed(1)}`,
    );
  }
  return lines.join('\n');
}

function csvEscape(value: string): string {
  if (/[",\n]/.test(value)) return `"${value.replace(/"/g, '""')}"`;
  return value;
}

export function downloadSpendingBriefCsv(model: ExpenseBudgetAnalysisModel, filename?: string): void {
  const csv = buildSpendingBriefCsv(model);
  const blob = new Blob([csv], { type: 'text/csv;charset=utf-8' });
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = filename ?? `finova-spending-brief-${model.periodLabel.replace(/\s+/g, '-')}.csv`;
  a.click();
  URL.revokeObjectURL(url);
}

/** Print-friendly HTML brief (browser Save as PDF). KSA scope — no tax appendix. */
export function buildSpendingBriefHtml(model: ExpenseBudgetAnalysisModel): string {
  const rows = model.categories
    .filter((c) => c.spentSar > 0 || c.limitSar > 0)
    .map(c=>{
      const utilization=c.status!=='no_budget'&&c.limitSar>0&&Number.isFinite(c.utilizationPct)?c.utilizationPct:null;
      const bar=utilization===null?0:Math.max(0,Math.min(100,utilization));
      const tone=utilization===null?'unknown':utilization>100?'over':'within';
      return `<tr><td>${escapeHtml(c.category)}</td><td class="num">${c.spentSar.toFixed(2)}</td><td class="num">${c.limitSar.toFixed(2)}</td><td><span class="util ${tone}">${utilization===null?'N/A':utilization.toFixed(1)+'%'}</span>${utilization===null?'':`<div class="track" aria-hidden="true"><span class="${tone}" style="width:${bar}%"></span></div>`}</td></tr>`;
    }).join('');
  return `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>Wealth &amp; spending brief (SAR)</title>
<style>*{box-sizing:border-box}body{font:14px/1.5 system-ui,sans-serif;padding:0 22px;color:#172554;max-width:980px;margin:24px auto}header{border-top:5px solid #2563eb;padding:16px 0 10px;border-bottom:1px solid #dbeafe}.eyebrow{font-size:10px;letter-spacing:.14em;color:#1d4ed8;font-weight:800}h1{font-size:26px;letter-spacing:-.035em;margin:4px 0}h2{font-size:17px;color:#1e3a8a;margin:18px 0 8px}.meta{color:#475569;font-size:12px}.grid{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:10px;margin:15px 0}.card{padding:12px;border:1px solid #bfdbfe;border-top:3px solid #2563eb;border-radius:10px;background:#eff6ff;break-inside:avoid}.card strong{display:block;font-size:20px;line-height:1.2;font-variant-numeric:tabular-nums;overflow-wrap:anywhere}.card.spent{background:#fff1f2;border-color:#fecdd3;border-top-color:#be123c}.card.saving{background:#f0fdf4;border-color:#bbf7d0;border-top-color:#15803d}.card.unknown{background:#fffbeb;border-color:#fde68a;border-top-color:#b45309}table{border-collapse:collapse;width:100%;margin-top:10px;table-layout:fixed}th,td{border-bottom:1px solid #e2e8f0;padding:8px 6px;font-size:12px;overflow-wrap:anywhere}th{background:#eaf2ff;text-align:left;color:#1e3a8a;font-size:10px;text-transform:uppercase}thead{display:table-header-group}tr{break-inside:avoid}tr:nth-child(even){background:#f8fafc}.num{text-align:right;font-variant-numeric:tabular-nums}.track{height:6px;border-radius:10px;background:#e2e8f0;margin-top:4px;overflow:hidden}.track span{display:block;height:100%;border-radius:10px;background:#2563eb}.track .over{background:#be123c}.util{font-weight:650;font-variant-numeric:tabular-nums}.util.over{color:#9f1239}.util.unknown{color:#92400e}.footer{border-top:1px solid #cbd5e1;padding-top:10px;font-size:11px;color:#475569}@page{size:A4;margin:12mm}@media print{body{margin:0;padding:0;max-width:none;-webkit-print-color-adjust:exact;print-color-adjust:exact}}@media screen and (max-width:420px){body{padding:0 10px}.card strong{font-size:15px}th,td{padding:5px 3px}}</style>
</head><body>
<header><div class="eyebrow">FINOVA · FINANCIAL REPORTS</div><h1>Wealth &amp; spending brief (SAR)</h1><p class="meta"><strong>Period:</strong> ${escapeHtml(model.periodLabel)} · <strong>Scope:</strong> ${escapeHtml(model.scope)}</p></header>
<div class="grid">
<div class="card spent">Spent<strong>${model.summary.expenseSar.toFixed(2)} SAR</strong></div>
<div class="card">Envelope<strong>${model.summary.budgetedSar.toFixed(2)} SAR</strong></div>
<div class="card">Variance<strong>${model.summary.budgetVarianceSar.toFixed(2)} SAR</strong></div>
<div class="card ${model.summary.savingsRatePct==null?'unknown':model.summary.savingsRatePct<0?'spent':'saving'}">Savings rate<strong>${model.summary.savingsRatePct==null?'N/A':model.summary.savingsRatePct.toFixed(1)+'%'}</strong></div>
</div>
<h2>Budget by category</h2>
<table><thead><tr><th>Category</th><th class="num">Spent (SAR)</th><th class="num">Budget (SAR)</th><th>Use %</th></tr></thead><tbody>${rows||'<tr><td colspan="4">No categories in this period.</td></tr>'}</tbody></table>
<p class="footer">KSA household cashflow brief — SAR only, no tax appendix. Red utilization indicates spending over the selected budget.</p>
</body></html>`;
}

function escapeHtml(s: string): string {
  return s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
}

export function downloadSpendingBriefPdf(model: ExpenseBudgetAnalysisModel): void {
  openHtmlForPrint(buildSpendingBriefHtml(model));
}
