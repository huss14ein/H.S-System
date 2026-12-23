import { buildInvestmentRoiCoverage, type RoiCoverageRow } from '../../services/investmentRoiCoverage';
import type { InvestmentCapitalSource } from '../../services/investmentCapitalResolve';
const sar=(n:number)=>new Intl.NumberFormat('en-US',{style:'currency',currency:'SAR',minimumFractionDigits:2,maximumFractionDigits:2}).format(n);

export function NetInvestedCaption({deposits,withdrawals,source}:{deposits?:number;withdrawals?:number;source?:InvestmentCapitalSource}) {
  const amount=(n?:number)=>typeof n==='number'&&Number.isFinite(n)?sar(n):'Unavailable';
  return <details className="w-full max-w-full min-w-0 mt-1 text-[10px] font-normal text-slate-500 leading-snug whitespace-normal break-words">
    <summary className="cursor-pointer inline-block max-w-full underline decoration-dotted underline-offset-2 focus-visible:outline focus-visible:outline-2 focus-visible:outline-indigo-500" title="Show recorded deposits and withdrawals">
      {source==='deposits'?'Deposits − withdrawals':'Recorded cash flows'} <span aria-hidden="true">ⓘ</span>
    </summary>
    <dl className="mt-1 space-y-1 text-left rounded border border-slate-200 bg-white p-2 w-full min-w-0" style={{overflowWrap:'anywhere'}}>
      <div><dt>Recorded deposits</dt><dd className="font-semibold tabular-nums text-slate-800">{amount(deposits)}</dd></div>
      <div><dt>Recorded withdrawals</dt><dd className="font-semibold tabular-nums text-slate-800">{amount(withdrawals)}</dd></div>
      {source!=='deposits'&&<div>Net capital may be estimated; these are recorded flows only.</div>}
    </dl>
  </details>;
}
export function InvestmentRoiCoverage({rows}:{rows:readonly RoiCoverageRow[]}) {
  const c=buildInvestmentRoiCoverage(rows);
  return <section aria-label="Partial investment return coverage" className="rounded-xl border border-slate-200 bg-white p-3 text-sm min-w-0">
    <p className="font-semibold text-slate-900">Full investment ROI unavailable</p>
    <p className="text-xs text-slate-500 mt-1">Verified return: {c.covered} of {c.total} platforms. Direct assets are excluded from this coverage.</p>
    {c.groups.map(g=><div key={g.asOf} className="mt-2 p-2 rounded-lg border border-slate-100 min-w-0 whitespace-normal break-words">
      <p className="text-sm font-semibold">Verified platform subset · {g.names.length} {g.names.length===1?'platform':'platforms'}</p>
      <p className="text-xs text-slate-500 mt-1">As of {new Intl.DateTimeFormat('en-GB',{dateStyle:'medium',timeStyle:'short',timeZone:'Asia/Riyadh'}).format(new Date(g.asOf))} (Riyadh)</p>
      <details className="text-xs mt-1 text-slate-600" style={{overflowWrap:'anywhere'}}><summary className="cursor-pointer">Included platforms</summary>{g.names.join(', ')}</details>
      <div className="mt-1 grid grid-cols-1 sm:grid-cols-3 gap-1 text-xs">
        <p>Growth: <strong className="tabular-nums">{''}{sar(g.growthSar)}</strong></p>
        <p>ROI: <strong>{''}{g.roiPct.toFixed(2)}%</strong></p>
        <p>Net capital: <strong className="tabular-nums">{sar(g.capitalSar)}</strong></p>
      </div>
      <p className="text-xs mt-1 text-slate-500">Subset only; not a total portfolio return. All included platforms require independent statement verification.</p>
    </div>)}
    {c.missing.length>0&&<details className="mt-2 text-xs text-slate-600 whitespace-normal break-words"><summary className="cursor-pointer">Awaiting verification ({c.missing.length})</summary><p className="mt-1">{c.missing.join(', ')}</p></details>}
  </section>;
}
