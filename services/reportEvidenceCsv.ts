import type {NativeEvidenceFilter,NativePeriodReport} from './recordedNativePeriodReport';
import {nativeEvidenceView} from './recordedNativePeriodReport';
import {minorText,type buildRecordedExpenseComparison} from './recordedExpenseComparison';
const text=(value:unknown)=>{const cell=String(value??'');const safe=/^[\s\u0000-\u001f]*[=+\-@]/.test(cell)?'\''+cell:cell;return '"'+safe.replace(/"/g,'""')+'"';};
const number=(v:string|number)=>{const s=String(v);return /^-?\d+(?:\.\d+)?$/.test(s)?s:'';};
const header=(fields:string[])=>fields.map(text).join(',');
export function nativeEvidenceCsv(r:NativePeriodReport,filter?:NativeEvidenceFilter){
 const rows=filter?nativeEvidenceView(r,filter):r.lines;
 return [header(['evidence_scope','from','through','currency','account_basis','recorded_category','purpose','recorded_credits','recorded_debits','occurrences','full_window_held','full_window_excluded','complete_aggregate']),
 ...rows.map(l=>[text(filter?'filtered recorded evidence':'recorded evidence'),text(r.start),text(r.end),text(l.currency),text(l.basis),text(l.category),text(l.kind),number(l.credit),number(l.debit),number(l.count),number(r.held),number(r.excluded),text('false')].join(','))].join('\r\n')+'\r\n';
}
export function recordedExpenseComparisonCsv(r:NonNullable<ReturnType<typeof buildRecordedExpenseComparison>>){
 return [header(['evidence_scope','previous_from','previous_through','current_from','current_through','currency','account_basis','recorded_category','previous_debits','current_debits','observed_delta','observed_change_pct','previous_occurrences','current_occurrences','previous_held','current_held','complete_aggregate']),
 ...r.groups.flatMap(g=>g.rows.map(l=>[text('recorded debit comparison'),text(r.range.previousFrom),text(r.range.previousTo),text(r.range.from),text(r.range.to),text(g.currency),text(g.basis),text(l.category),number(minorText(l.previous)),number(minorText(l.current)),number(minorText(l.delta)),number(l.rate?.replace('%','').replace(/^\+/,'')??''),number(l.previousRows.length),number(l.currentRows.length),number(r.previousHeld),number(r.currentHeld),text('false')].join(',')))].join('\r\n')+'\r\n';
}
