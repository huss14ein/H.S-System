export type SecMapping={symbol:string;cik:string;title:string};
export type SecObservation={start?:string;end:string;value:string;filed:string;form:string;accession:string;cik:string};
export type SecMetric={key:string;label:string;unit:'USD'|'USD/shares';kind:'annual-flow'|'annual-point';observations:SecObservation[]};
const ok=(x:unknown):x is Record<string,unknown>=>!!x&&typeof x==='object'&&!Array.isArray(x);
const date=(s:unknown,today:string):s is string=>typeof s==='string'&&/^\d{4}-\d{2}-\d{2}$/.test(s)&&s<=today&&Number.isFinite(Date.parse(s))&&new Date(s).toISOString().slice(0,10)===s;
const cik=(x:unknown):string|null=>typeof x==='number'&&Number.isSafeInteger(x)&&x>0?String(x).padStart(10,'0'):typeof x==='string'&&/^\d{1,10}$/.test(x)&&Number(x)>0?x.padStart(10,'0'):null;
export function matchSecTicker(mapping:unknown,symbol:string):SecMapping|null{
 if(!ok(mapping)||!/^[A-Z0-9]{1,10}(?:-[A-Z])?$/.test(symbol))return null;
 const rows=Object.values(mapping).filter(r=>ok(r)&&r.ticker===symbol).flatMap(r=>{const v=r as Record<string,unknown>,c=cik(v.cik_str);return c&&typeof v.title==='string'&&v.title.trim()?[{symbol,cik:c,title:v.title}]:[];});
 return rows.length===1?rows[0]:null;
}
const specs:Array<[string,string,SecMetric['unit'],SecMetric['kind']]>=[
 ['RevenueFromContractWithCustomerExcludingAssessedTax','Revenue from contracts excluding assessed tax','USD','annual-flow'],
 ['Revenues','Reported revenues','USD','annual-flow'],
 ['SalesRevenueNet','Net sales revenue','USD','annual-flow'],
 ['GrossProfit','Gross profit','USD','annual-flow'],
 ['OperatingIncomeLoss','Operating income (loss)','USD','annual-flow'],
 ['NetIncomeLoss','Net income (loss)','USD','annual-flow'],
 ['NetCashProvidedByUsedInOperatingActivities','Cash from operations','USD','annual-flow'],
 ['PaymentsToAcquirePropertyPlantAndEquipment','Capital expenditure (payments to acquire PPE)','USD','annual-flow'],
 ['PaymentsOfDividends','Dividends paid','USD','annual-flow'],
 ['PaymentsForRepurchaseOfCommonStock','Share repurchases','USD','annual-flow'],
 ['Assets','Total assets','USD','annual-point'],
 ['AssetsCurrent','Current assets','USD','annual-point'],
 ['LiabilitiesCurrent','Current liabilities','USD','annual-point'],
 ['CashAndCashEquivalentsAtCarryingValue','Cash and equivalents','USD','annual-point'],
 ['LongTermDebtCurrent','Current portion of long-term debt','USD','annual-point'],
 ['LongTermDebtNoncurrent','Noncurrent long-term debt','USD','annual-point'],
 ['StockholdersEquity','Stockholders equity','USD','annual-point'],
 ['EarningsPerShareDiluted','Diluted EPS','USD/shares','annual-flow'],
];
const formOk=(s:unknown):s is string=>typeof s==='string'&&['10-K','10-K/A','20-F','20-F/A','40-F','40-F/A'].includes(s);
function exactVal(v:unknown,unit:SecMetric['unit']):string|null{
 if(typeof v!=='number'||!Number.isFinite(v))return null;
 if(unit==='USD'){return Number.isSafeInteger(v)?String(v):null;}
 return /^-?\d{1,10}(?:\.\d{1,8})?$/.test(String(v))?String(v):null;
}
export function parseSecFacts(raw:unknown,identity:SecMapping,today:string):SecMetric[]{
 if(!ok(raw)||cik(raw.cik)!==identity.cik||typeof raw.entityName!=='string'||!raw.entityName.trim()||!ok(raw.facts)||!ok(raw.facts['us-gaap']))return [];
 const source=raw.facts['us-gaap'];
 return specs.flatMap(([key,label,unit,kind])=>{
  const obj=source[key];if(!ok(obj)||!ok(obj.units)||!Array.isArray(obj.units[unit]))return [];
  const groups=new Map<string,SecObservation[]>();for(const f of obj.units[unit]){
   if(!ok(f)||!date(f.end,today)||!date(f.filed,today)||f.filed<f.end||f.fp!=='FY'||!formOk(f.form)||typeof f.accn!=='string'||!/^\d{10}-\d{2}-\d{6}$/.test(f.accn))continue;
   const value=exactVal(f.val,unit);if(value===null)continue;
   let start:string|undefined;
   if(kind==='annual-flow'){if(!date(f.start,today))continue;const days=(Date.parse(f.end)-Date.parse(f.start))/86400000+1;if(days<350||days>380)continue;start=f.start;}
   else if(f.start!==undefined)continue;
   const observation={start,end:f.end,value,filed:f.filed,form:f.form,accession:f.accn,cik:identity.cik};
   const k=f.end;groups.set(k,[...(groups.get(k)??[]),observation]);
  }
  // Use latest published filing for an identical period only; ambiguity within latest filing held.
  const rows:SecObservation[]=[];
  for(const all of groups.values()){const latest=all.map(r=>r.filed).sort().pop()!;const same=all.filter(r=>r.filed===latest);if(new Set(same.map(r=>r.start??'point')).size!==1||new Set(same.map(r=>r.value)).size!==1)continue;rows.push(same.sort((a,b)=>a.accession.localeCompare(b.accession))[0]);}
  rows.sort((a,b)=>b.end.localeCompare(a.end));const unique=rows.filter(r=>rows.filter(t=>t.end.slice(0,4)===r.end.slice(0,4)).length===1).slice(0,10);
  return unique.length?[{key,label,unit,kind,observations:unique}]:[];
 });
}
export const secArchiveLink=(o:SecObservation)=>'https://www.sec.gov/Archives/edgar/data/'+Number(o.cik)+'/'+o.accession.replace(/-/g,'')+'/';
