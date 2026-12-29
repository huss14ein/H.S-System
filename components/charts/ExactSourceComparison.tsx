import {usePrivacyMask} from '../../context/PrivacyContext';
import {exactWealthDecimal,exactWealthLabel,type Fraction} from '../../services/exactWealthRiskScenario';
export type ComparisonRow={key:string;label:string;values:{label:string;value:Fraction|null}[]};
export const comparisonMinor=(v:unknown):Fraction|null=>typeof v==='bigint'?{n:v,d:100n}:typeof v==='string'&&/^-?(0|[1-9]\d*)$/.test(v)?{n:BigInt(v),d:100n}:null;
export const comparisonDecimal=exactWealthDecimal;
const valid=(v:Fraction|null):v is Fraction=>!!v&&v.d>0n;
const abs=(v:bigint)=>v<0n?-v:v;
export function comparisonScale(rows:ComparisonRow[]):Fraction|null {
 let max:Fraction|null=null;
 for(const r of rows)for(const s of r.values){if(!valid(s.value))continue;const v={n:abs(s.value.n),d:s.value.d};if(max===null||v.n*max.d>max.n*v.d)max=v;}
 return max;
}
export function comparisonWidth(v:Fraction,max:Fraction|null):string{
 if(!valid(v)||!max||max.n<=0n)return '0%';
 const size=abs(v.n)*max.d*1000000n/(v.d*max.n);
 return (size/10000n).toString()+'.'+(size%10000n).toString().padStart(4,'0')+'%';
}
/** Display-only geometry; never computes balances, changes source authority, or makes unknowns zero. */
export default function ExactSourceComparison({title,caption,unit,rows}:{title:string;caption:string;unit:string;rows:ComparisonRow[]}){
 const {maskSensitive}=usePrivacyMask();
 if(maskSensitive)return <figure aria-label={title} className="rounded-lg border p-3"><figcaption>{title}</figcaption><p>Comparison amounts and geometry hidden for privacy.</p></figure>;
 const max=comparisonScale(rows);
 const signed=rows.some(r=>r.values.some(s=>valid(s.value)&&s.value.n<0n));
 return <figure aria-label={title} className="rounded-lg border border-slate-200 p-3 space-y-2 min-w-0 break-words">
 <figcaption><h4 className="font-semibold">{title}</h4><p className="text-xs text-slate-600">{caption} · Shared scale in {unit}; exact values are printed alongside bars. {signed?'Negative values extend left of zero; positive values right.':''}</p></figcaption>
 {max===null&&<p role="status">N/A · no comparable verified values.</p>}{max?.n===0n&&<p>All available values are explicitly zero.</p>}
 {rows.map(r=><div key={r.key} className="border-b border-slate-100 pb-2 space-y-1"><p className="font-medium text-sm">{r.label}</p>{r.values.map((s,i)=><div key={s.label} className="space-y-1"><p className="text-xs tabular-nums break-all">{s.label}: {valid(s.value)?exactWealthLabel(s.value,' '+unit):'N/A'}</p>{valid(s.value)&&<div aria-hidden="true" className="h-2 rounded bg-slate-100 overflow-hidden flex">{signed?<><div className="w-1/2 border-r border-slate-500 flex justify-end">{s.value.n<0n&&<span className="h-2 bg-rose-500 rounded" style={{width:comparisonWidth(s.value,max)}}/>}</div><div className="w-1/2">{s.value.n>=0n&&<span className={'block h-2 rounded '+(i%2?'bg-emerald-500':'bg-indigo-500')} style={{width:comparisonWidth(s.value,max)}}/>}</div></>:<span className={'h-2 rounded '+(i%2?'bg-emerald-500':'bg-indigo-500')} style={{width:comparisonWidth(s.value,max)}}/>}</div>}</div>)}</div>)}
 </figure>;
}
