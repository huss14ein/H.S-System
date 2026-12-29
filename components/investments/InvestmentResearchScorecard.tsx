import {useContext,useState} from 'react';
import Decimal from 'decimal.js';
import {AuthContext} from '../../context/AuthContext';
import {usePrivacyMask} from '../../context/PrivacyContext';

export const researchCriteria = [
 ['Business and moat','Business model, durable competitive advantage, pricing power, customer concentration'],
 ['Financial record','Revenue, earnings and cash-flow history; use ten fiscal years or disclose shorter verified coverage'],
 ['Cash flow and capital returns','Operating cash flow, capex, FCF, invested capital and ROIC formula'],
 ['Debt and liquidity','Gross debt, cash, debt maturities, interest coverage and covenant risk'],
 ['Management and allocation','Incentives, capital allocation, dilution, buybacks and dividend discipline'],
 ['Stress and resilience','Downside scenario, operating risks and sensitivity to recession or rates'],
 ['Conservative valuation','Valuation method, explicit conservative assumptions and dated market price'],
] as const;
type Evidence={rating:string;weight:string;source:string;date:string;period:string;metric:string;unit:string;reason:string};
export const blankResearch=():Evidence[]=>researchCriteria.map(()=>({rating:'',weight:'1',source:'',date:'',period:'',metric:'',unit:'',reason:''}));
export function validResearchDate(v:string){return /^\d{4}-\d{2}-\d{2}$/.test(v)&&!Number.isNaN(Date.parse(v))&&new Date(v).toISOString().slice(0,10)===v&&v<=new Date().toISOString().slice(0,10);}
export function validEvidence(r:Evidence){
 return /^[1-5]$/.test(r.rating)&&/^[1-9]\d{0,2}$/.test(r.weight)&&!!r.source.trim()&&!/^javascript:/i.test(r.source.trim())&&validResearchDate(r.date)&&[r.period,r.metric,r.unit,r.reason].every(v=>!!v.trim());
}
export function calculateResearchScore(rows:Evidence[]){
 if(rows.length!==researchCriteria.length||!rows.every(validEvidence))return null;
 const total=rows.reduce((a,r)=>a+Number(r.rating)*Number(r.weight),0),weight=rows.reduce((a,r)=>a+Number(r.weight),0);
 return new Decimal(total).mul(20).div(weight).toFixed(2);
}
export function marginOfSafety(price:string,value:string){
 if(!/^\d+(\.\d{1,12})?$/.test(price)||!/^\d+(\.\d{1,12})?$/.test(value))return null;
 const p=new Decimal(price),v=new Decimal(value);
 return p.gt(0)&&v.gt(0)?v.minus(p).div(v).mul(100).toFixed(2):null;
}
const field='block w-full min-w-0 rounded-lg border border-slate-300 bg-white p-2 text-sm';
type Draft={symbol:string;rows:Evidence[];price:string;value:string;currency:string;valuationDate:string;priceSource:string;assumptions:string};
type Version={savedAt:string;draft:Draft};
const draftFields=['symbol','price','value','currency','valuationDate','priceSource','assumptions'] as const;
const evidenceFields=['rating','weight','source','date','period','metric','unit','reason'] as const;
export function validateResearchArchive(input:unknown,owner:string):Version[]{
 if(!input||typeof input!=='object')throw Error('Invalid archive');
 const x=input as {format?:unknown;versions?:unknown;owner?:unknown};
 if(x.owner!==owner||x.format!=='finova-research-v1'||!Array.isArray(x.versions)||x.versions.length<1||x.versions.length>100)throw Error('Unsupported research archive');
 const str=(v:unknown)=>typeof v==='string'&&v.length<=4000;
 return x.versions.map((v:unknown)=>{
  if(!v||typeof v!=='object')throw Error('Invalid version');
  const {savedAt,draft}=v as Version;
  if(typeof savedAt!=='string'||!/^\d{4}-\d{2}-\d{2}T/.test(savedAt)||Number.isNaN(Date.parse(savedAt))||!draft||!draftFields.every(k=>str(draft[k]))||!Array.isArray(draft.rows)||draft.rows.length!==researchCriteria.length||!draft.rows.every(r=>r&&evidenceFields.every(k=>str(r[k]))))throw Error('Invalid version content');
  return {savedAt,draft:{...Object.fromEntries(draftFields.map(k=>[k,draft[k]])),rows:draft.rows.map(r=>Object.fromEntries(evidenceFields.map(k=>[k,r[k]])))} as unknown as Draft};
 });
}
async function archiveDigest(payload:unknown){const bytes=new TextEncoder().encode(JSON.stringify(payload));return Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',bytes))).map(x=>x.toString(16).padStart(2,'0')).join('')}
function Worksheet({owner,scopedSymbol}:{owner:string;scopedSymbol?:string}){
 const [rows,setRows]=useState(blankResearch),[symbol,setSymbol]=useState(scopedSymbol??''),[price,setPrice]=useState(''),[value,setValue]=useState(''),[currency,setCurrency]=useState(''),[valuationDate,setValuationDate]=useState(''),[priceSource,setPriceSource]=useState(''),[assumptions,setAssumptions]=useState('');
 const [versions,setVersions]=useState<Version[]>([]),[imported,setImported]=useState<Version[]|null>(null),[archiveError,setArchiveError]=useState('');
 const draft:Draft={symbol,rows,price,value,currency,valuationDate,priceSource,assumptions};
 function restore(v:Version){const d=v.draft;setSymbol(d.symbol);setRows(d.rows);setPrice(d.price);setValue(d.value);setCurrency(d.currency);setValuationDate(d.valuationDate);setPriceSource(d.priceSource);setAssumptions(d.assumptions)}
 function saveVersion(){if(versions.length>=100){setArchiveError('Archive limit reached; export before starting a new archive.');return}setVersions(v=>[...v,{savedAt:new Date().toISOString(),draft}]);setArchiveError('')}
 async function download(){const next=versions.length?versions:[{savedAt:new Date().toISOString(),draft}];const payload={format:'finova-research-v1',owner,versions:next};const checksum=await archiveDigest(payload);const url=URL.createObjectURL(new Blob([JSON.stringify({...payload,checksum},null,2)],{type:'application/json'}));const a=document.createElement('a');a.href=url;a.download='finova-private-research.json';a.click();setTimeout(()=>URL.revokeObjectURL(url),1000)}
 const valuation=validResearchDate(valuationDate)&&currency.trim()&&priceSource.trim()&&assumptions.trim()?marginOfSafety(price,value):null;
 const score=symbol.trim()&&valuation!==null?calculateResearchScore(rows):null;
 function edit(i:number,k:keyof Evidence,v:string){setRows(old=>old.map((r,n)=>n===i?{...r,[k]:v}:r))}
 return <section aria-label="Investment research scorecard" className="rounded-2xl bg-white border border-slate-200 p-4 space-y-4 min-w-0">
 <h2 className="font-semibold text-lg">Investment research scorecard</h2>
 <p className="text-xs text-slate-600">Manual evidence worksheet, not a recommendation or verified market feed. Scores are your judgment, not confirmed facts. Draft is temporary until you explicitly save a private research version and export the archive. No server storage; keep downloaded files private. No trades, portfolio balances or ROI change.</p>
 <div className="flex flex-wrap gap-2">
 <button type="button" className="border rounded-lg p-2" onClick={saveVersion}>Save research version</button><button type="button" className="border rounded-lg p-2" onClick={download}>Export private archive</button>
 <label className="block">Import research archive<input className={field} type="file" accept=".json,application/json" onChange={async e=>{const f=e.target.files?.[0];e.target.value='';if(!f)return;setImported(null);try{if(f.size>2000000)throw Error('File too large');const raw=JSON.parse(await f.text());const {checksum,...payload}=raw;if(typeof checksum!=='string'||checksum!==await archiveDigest(payload))throw Error('Archive checksum mismatch');const versions=validateResearchArchive(payload,owner);if(scopedSymbol&&versions.some(v=>v.draft.symbol.toUpperCase()!==scopedSymbol.toUpperCase()))throw Error('Archive contains other instruments; use the unscoped research worksheet to review it.');setImported(versions);setArchiveError('')}catch(err){setArchiveError(err instanceof Error?err.message:'Invalid archive')}}}/></label>
 </div>
 {archiveError&&<p role="alert">{archiveError}</p>}
 {imported&&<div className="border rounded-lg p-2"><p role="status">{imported.length} imported draft versions. Checksum detects accidental alteration, not source authenticity. Evidence is not independently verified. Replace archive and current draft?</p><button type="button" className="border p-2" onClick={()=>{setVersions(imported);restore(imported[imported.length-1]);setImported(null)}}>Confirm import</button> <button type="button" className="border p-2" onClick={()=>setImported(null)}>Cancel import</button></div>}
 {versions.length>0&&<details><summary>Saved version history ({versions.length})</summary><ul>{versions.map((v,i)=><li key={i} className="flex flex-wrap gap-2 py-1"><span>{v.savedAt} · {v.draft.symbol||'Untitled'} · {v.draft.rows.filter(validEvidence).length}/{researchCriteria.length} evidence sections</span><button type="button" className="border rounded p-1" onClick={()=>restore(v)}>Load version {i+1}</button></li>)}</ul></details>}
 <label className="block">Company / ticker<input className={field} value={symbol} readOnly={!!scopedSymbol} onChange={e=>setSymbol(e.target.value)}/></label>
 <p role="status" className="font-semibold">Overall score: {score===null?'N/A':score+' / 100'} · {rows.filter(validEvidence).length}/{researchCriteria.length} evidence sections complete</p>
 {researchCriteria.map(([title,guide],i)=><fieldset key={title} className="rounded-lg border border-slate-200 p-3 space-y-2 min-w-0"><legend className="font-semibold">{title}</legend><p className="text-xs text-slate-600">{guide}</p>
 <div className="grid grid-cols-1 sm:grid-cols-2 gap-2">
 <label>Rating (1 weak – 5 strong)<select className={field} value={rows[i].rating} onChange={e=>edit(i,'rating',e.target.value)}><option value="">Not assessed</option>{[1,2,3,4,5].map(n=><option key={n}>{n}</option>)}</select></label>
 <label>Relative weight (1–999)<input className={field} inputMode="numeric" value={rows[i].weight} onChange={e=>edit(i,'weight',e.target.value)}/></label>
 {([['source','Source URL / filing or document reference'],['date','Source date'],['period','Fiscal period(s) covered / gaps'],['metric','Exact observed metric(s) / native amounts'],['unit','Native unit or currency (or qualitative)'],['reason','Evidence and interpretation']] as [keyof Evidence,string][]).map(([key,label])=><label key={key}>{label}<input type={key==='date'?'date':'text'} className={field} value={rows[i][key]} onChange={e=>edit(i,key,e.target.value)}/></label>)}
 </div></fieldset>)}
 <fieldset className="rounded-lg border border-slate-200 p-3 space-y-2"><legend className="font-semibold">Valuation scenario (same native currency per share)</legend>
 <div className="grid grid-cols-1 sm:grid-cols-2 gap-2">
 {([['Observed price',price,setPrice],['Conservative estimated value',value,setValue],['Native currency',currency,setCurrency],['Valuation / quote date',valuationDate,setValuationDate],['Price source URL / reference',priceSource,setPriceSource],['Method and assumptions (growth, discount rate, downside)',assumptions,setAssumptions]] as [string,string,(v:string)=>void][]).map(([label,v,set])=><label key={label}>{label}<input className={field} type={label==='Valuation / quote date'?'date':'text'} value={v} onChange={e=>set(e.target.value)}/></label>)}</div>
 <p role="status">Scenario margin of safety (estimated value − price) / estimated value: {valuation===null?'N/A':valuation+'%'}. Not a price target.</p></fieldset>
 </section>
}
export default function InvestmentResearchScorecard({symbol}:{symbol?:string}={}){
 const auth=useContext(AuthContext);const {maskSensitive}=usePrivacyMask();
 if(!auth?.user?.id||String(auth.userRole??'').toLowerCase()!=='admin'||maskSensitive)return null;
 return <Worksheet key={auth.user.id+':'+(symbol??'all')} owner={auth.user.id} scopedSymbol={symbol}/>;
}
