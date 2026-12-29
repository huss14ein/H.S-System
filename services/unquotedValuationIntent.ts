import {exactNativeDecimal,exactRetirementMinorValue,exactUnitMark} from './unquotedValuation';
import {decimalRational} from './exactVerifiedRealizedProjection';
import {validArchiveDay} from './recordedWealthArchive';
export function sameNativeDecimal(a:unknown,b:unknown):boolean{
 if(typeof a!=='string'||typeof b!=='string'||!exactNativeDecimal(a)||!exactNativeDecimal(b))return false;
 const x=decimalRational(a),y=decimalRational(b);return x.n*y.d===y.n*x.d;
}
type Input={date:string;today:string;amount:string;source:string;explicitZero:boolean;method:string;kind:string;currency:string;units:string;nav:string;fx:string;fxReference:string;priorDate?:string|null};
export function valuationIntentError(i:Input):string|null{
 if(!validArchiveDay(i.date)||!validArchiveDay(i.today)||i.date>i.today)return 'Choose a valid valuation date no later than today.';
 if(i.priorDate&&i.date<i.priorDate)return 'Earlier dated revision requires chronology review.';
 if(!exactNativeDecimal(i.amount)||!i.source.trim()||i.source.trim().length>300)return 'Exact value and source reference required.';
 if(sameNativeDecimal(i.amount,'0')&&!i.explicitZero)return 'Explicitly confirm a genuine zero value.';
 if(i.kind==='retirement'&&!exactRetirementMinorValue(i.amount))return 'Retirement provider observation requires exact native currency minor units; no rounding.';
 if(i.kind!=='retirement'&&i.method==='provider_unit_nav'){
  const mark=exactUnitMark(i.units,i.nav);if(!mark)return 'Enter exact positive units and nonnegative NAV at the same cutoff.';
  const expected=decimalRational(i.amount);
  if(BigInt(mark.numerator)*expected.d!==expected.n*BigInt(mark.denominator))return 'Total must equal reported units × NAV exactly.';
 }
 if(i.kind!=='retirement'&&i.currency==='USD'&&(i.fx||i.fxReference)){
  if(!exactNativeDecimal(i.fx)||sameNativeDecimal(i.fx,'0')||!i.fxReference.trim())return 'Enter positive exact same-date FX and its source reference together.';
 }
 return null;
}
export type ValuationReadback={kind:string;subjectId:string;markId:string;date?:string;amount?:string;source?:string;reverse?:boolean};
type Mark={id:string;as_of:string;amount:string;source_reference:string;authority:string;voided?:boolean};
export function verifiedValuationReadback(rows:{kind:string;id:string;history:Mark[]}[],expected:ValuationReadback):boolean{
 const subject=rows.filter(s=>s.kind===expected.kind&&s.id===expected.subjectId);
 if(subject.length!==1)return false;
 const matches=subject[0].history.filter(m=>m.id===expected.markId);if(matches.length!==1)return false;
 const m=matches[0];
 if(expected.reverse)return m.voided===true;
 return m.voided!==true&&m.authority==='owner_reported'&&m.as_of===expected.date&&sameNativeDecimal(m.amount,expected.amount)&&m.source_reference.trim()===expected.source?.trim();
}
