import type {SupabaseClient} from '@supabase/supabase-js';
export type ClientScheduledJob='net_worth_snapshot'|'recurring_due';
export type JobResult='completed'|'no_due_work'|'data_held';
export const riyadhDateParts=(date=new Date())=>{const parts=new Intl.DateTimeFormat('en-CA',{timeZone:'Asia/Riyadh',year:'numeric',month:'2-digit',day:'2-digit'}).formatToParts(date);const val=(type:string)=>Number(parts.find(p=>p.type===type)?.value);return {year:val('year'),month:val('month'),day:val('day')};};
/** The server owns the once-per-period claim. Missing/failed RPC is a hard pause; no local fallback. */
export async function runControlledClientJob(client:SupabaseClient|null,job:ClientScheduledJob,worker:()=>Promise<JobResult>):Promise<boolean>{
 if(!client)return false;let id:string;
 try{const {data,error}=await client.rpc('claim_my_finova_job',{p_job:job});if(error||data?.status!=='claimed'||typeof data.run_id!=='string')return false;id=data.run_id;}catch{return false;}
 let outcome:JobResult|'runtime_failure';try{outcome=await worker();}catch{outcome='runtime_failure';}
 try{const s=outcome==='runtime_failure'?'failed':outcome==='data_held'?'held':'succeeded';const {data,error}=await client.rpc('finish_my_finova_job',{p_run:id,p_job:job,p_status:s,p_reason:outcome});return !error&&data===true&&s==='succeeded';}catch{return false;}
}
