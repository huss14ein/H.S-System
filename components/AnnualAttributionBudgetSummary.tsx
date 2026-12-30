import type { AnnualAllocationSummary } from '../services/annualBudgetAttributionProjection';

const fmt=(minor:number|null)=>minor==null?'Unavailable':new Intl.NumberFormat('en-US',{minimumFractionDigits:2,maximumFractionDigits:2}).format(minor/100)+' SAR';
export default function AnnualAttributionBudgetSummary({summary,showTitle=true}:{summary:AnnualAllocationSummary;showTitle?:boolean}){
  return <section aria-label="Annual allocation-adjusted recorded budget" className="min-w-0 rounded-lg border border-slate-200 bg-slate-50 p-3 text-xs space-y-2">
    {showTitle&&<h4 className="font-semibold text-slate-900">{summary.category} · FY {summary.year}</h4>}
    <dl className="grid grid-cols-1 sm:grid-cols-2 gap-x-3 gap-y-2 tabular-nums">
      {[
        ['Approved annual cap',summary.capMinor],
        ['Chronological recorded spending',summary.chronologicalMinor],
        ['Allocated in from later year',summary.incomingMinor],
        ['Allocated out to prior year',summary.outgoingMinor],
        ['Allocation-adjusted recorded spending',summary.adjustedMinor],
        [summary.recordedRemainderMinor!=null&&summary.recordedRemainderMinor<0?'Recorded excess (unverified)':'Recorded remaining (unverified)',summary.recordedRemainderMinor==null?null:Math.abs(summary.recordedRemainderMinor)]
      ].map(([label,value])=><div key={String(label)} className="min-w-0"><dt className="text-slate-600">{label}</dt><dd className="font-semibold break-words">{fmt(value as number|null)}</dd></div>)}
    </dl>
    <p className="text-slate-600">Current full-year personal recorded arithmetic only, not verified headroom or available cash. Original transaction dates and cash balances are unchanged.</p>
  </section>;
}
