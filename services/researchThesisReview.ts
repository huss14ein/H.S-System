import Decimal from 'decimal.js';
import type {SupabaseClient} from '@supabase/supabase-js';
export const RESEARCH_THESIS_ENTRY='research-thesis-review';
export type ThesisReviewDraft={symbol:string;currency:'USD'|'SAR';reportDate:string;source:string;thesis:string;risks:string;invalidation:string;decision:'unchanged'|'strengthened'|'weakened'|'invalidated'|'';metric:string;priorDate:string;prior:string;current:string;unit:string};
const day=(v:string,today:string)=>/^\d{4}-\d{2}-\d{2}$/.test(v)&&v<=today&&Number.isFinite(Date.parse(v))&&new Date(v).toISOString().slice(0,10)===v;
const text=(v:string,max=2000)=>v.trim().length>0&&v.length<=max;
const val=(v:string)=>/^-?\d{1,15}(?:\.\d{1,10})?$/.test(v.trim())?new Decimal(v.trim()):null;
export function validateThesisReview(d:ThesisReviewDraft,today:string){
 if(!/^[A-Z0-9]{1,12}(?:[.\-][A-Z0-9]{1,6})?$/.test(d.symbol)||!['USD','SAR'].includes(d.currency)||!day(d.reportDate,today)||!text(d.source,1000)||/^\s*(javascript|data):/i.test(d.source)||!text(d.thesis)||!text(d.risks)||!text(d.invalidation)||!['unchanged','strengthened','weakened','invalidated'].includes(d.decision))return null;
 const some=[d.metric,d.priorDate,d.prior,d.current,d.unit].some(v=>v.trim()!=='');
 const prior=val(d.prior),current=val(d.current);
 if(some&&(!text(d.metric,100)||!day(d.priorDate,today)||d.priorDate>=d.reportDate||prior===null||current===null||!text(d.unit,80)))return null;
 const change=some&&prior&&current?current.minus(prior).toFixed():undefined;
 const body=['Report: '+d.reportDate,'Source: '+d.source.trim(),'Thesis: '+d.thesis.trim(),'Risks: '+d.risks.trim(),'Invalidation: '+d.invalidation.trim(),'Owner assessment: '+d.decision,...(change!==undefined?['Comparable metric: '+d.metric.trim()+' ('+d.unit.trim()+')','Prior '+d.priorDate+': '+d.prior.trim(),'Current '+d.reportDate+': '+d.current.trim(),'Observed change: '+change+' '+d.unit.trim()]:[])].join('\n');
 return {body,tags:['finova-research-thesis-v1','currency:'+d.currency,'report:'+d.reportDate,'assessment:'+d.decision],change};
}
export type ThesisReviewEntry={id:string;user_id:string;symbol:string;entry_type:string;body:string;tags:string[];created_at:string};
const columns='id,user_id,symbol,entry_type,body,tags,created_at';
export function matchThesisEntry(row:unknown,owner:string,symbol:string,currency:string):ThesisReviewEntry|null{
 if(!row||typeof row!=='object')return null;const r=row as ThesisReviewEntry;
 return typeof r.id==='string'&&r.user_id===owner&&r.symbol===symbol&&r.entry_type===RESEARCH_THESIS_ENTRY&&typeof r.body==='string'&&Array.isArray(r.tags)&&r.tags.includes('finova-research-thesis-v1')&&r.tags.includes('currency:'+currency)&&typeof r.created_at==='string'&&Number.isFinite(Date.parse(r.created_at))?r:null;
}
export async function reviewContentId(owner:string,symbol:string,body:string,tags:string[]){
 const bytes=new Uint8Array(await crypto.subtle.digest('SHA-256',new TextEncoder().encode(JSON.stringify([owner,symbol,body,tags])))).slice(0,16);
 bytes[6]=(bytes[6]&15)|80;bytes[8]=(bytes[8]&63)|128;
 const s=Array.from(bytes,x=>x.toString(16).padStart(2,'0')).join('');
 return [s.slice(0,8),s.slice(8,12),s.slice(12,16),s.slice(16,20),s.slice(20)].join('-');
}
export async function readResearchThesisReviews(client:SupabaseClient,owner:string,symbol:string,currency:string){
 const {data,error}=await client.from('investment_journal_entries').select(columns).eq('user_id',owner).eq('symbol',symbol).eq('entry_type',RESEARCH_THESIS_ENTRY).contains('tags',['currency:'+currency,'finova-research-thesis-v1']).order('created_at',{ascending:false}).limit(100);
 if(error||!Array.isArray(data))throw Error('Research journal unavailable.');
 const rows=data.map(x=>matchThesisEntry(x,owner,symbol,currency));if(rows.some(x=>!x))throw Error('Research journal scope mismatch.');
 return rows as ThesisReviewEntry[];
}
export async function saveResearchThesisReview(client:SupabaseClient,owner:string,draft:ThesisReviewDraft,today:string){
 const raw=validateThesisReview(draft,today);if(!raw)throw Error('Review is incomplete or invalid.');
 const id=await reviewContentId(owner,draft.symbol,raw.body,raw.tags);
 const payload={id,user_id:owner,symbol:draft.symbol,entry_type:RESEARCH_THESIS_ENTRY,body:raw.body,tags:raw.tags};
 // Stable content ID makes retries safe; never update existing or unrelated journal entries.
 const read=async()=>{const {data,error}=await client.from('investment_journal_entries').select(columns).eq('user_id',owner).eq('id',id).maybeSingle();if(error)throw Error('Readback unavailable. Retry this exact review without editing.');return data;};
 let row=await read();
 if(!row){try{await client.from('investment_journal_entries').insert(payload);}catch{/* verify exact durable readback before reporting success */}row=await read();}
 const record=matchThesisEntry(row,owner,draft.symbol,draft.currency);
 if(!record||record.id!==id||record.body!==raw.body||JSON.stringify(record.tags)!==JSON.stringify(raw.tags))throw Error('Save is not verified. No duplicate will be created if this exact review is retried.');
 return record;
}
