/** Server-only dispatcher candidate. No flag or credential is created by the build. */
export type ServerJob='weekly_digest'|'rewards_expiry';
export type DispatchResult='paused'|'not_due'|'configuration_held'|'accepted'|'unknown';
const jobs={
 weekly_digest:{flag:'FINOVA_WEEKLY_DIGEST_TRIGGER_ENABLED',path:'send-weekly-digest',header:'x-weekly-digest-secret',secret:'WEEKLY_DIGEST_SECRET',cron:'0 6 * * 1'},
 rewards_expiry:{flag:'FINOVA_REWARDS_EXPIRY_TRIGGER_ENABLED',path:'rewards-expiry-scan',header:'x-rewards-expiry-secret',secret:'REWARDS_EXPIRY_SCAN_SECRET',cron:'0 0 * * *'}
} as const;
export const serverScheduleManifest=jobs;
/** Weekly Monday 09:00 and daily 03:00 Asia/Riyadh; allow only their scheduled hour.
 * No automatic retry on unknown external outcome. SQL claims still enforce once per period. */
export async function dispatchServerScheduledJob(job:ServerJob,env:Record<string,string|undefined>,transport:typeof fetch=fetch,now=new Date()):Promise<DispatchResult>{
 const j=jobs[job];
 if(env.FINOVA_MANAGED_SCHEDULER_ACTIVATED!=='true'||env[j.flag]!=='true')return 'paused';
 if(!Number.isFinite(now.getTime())||(job==='weekly_digest'?(now.getUTCDay()!==1||now.getUTCHours()!==6):now.getUTCHours()!==0))return 'not_due';
 const secret=env[j.secret],gateway=env.FINOVA_SCHEDULER_GATEWAY_TOKEN;
 if(!secret||!gateway||secret===gateway)return 'configuration_held';
 let u:URL;try{u=new URL(env.FINOVA_SCHEDULER_SUPABASE_URL??'');}catch{return 'configuration_held';}
 if(u.protocol!=='https:'||!/^([a-z0-9]+)\.supabase\.co$/.test(u.hostname)||u.port||u.username||u.password||u.pathname!=='/'||u.search||u.hash)return 'configuration_held';
 try{
  const response=await transport(new URL('/functions/v1/'+j.path,u),{method:'POST',redirect:'error',headers:{[j.header]:secret,Authorization:'Bearer '+gateway,'Content-Type':'application/json'},body:'{}',signal:AbortSignal.timeout(25000)});
  if(!response.ok)return 'unknown';
  // A response is transport acceptance, not certification of the scheduled accounting work.
  return 'accepted';
 }catch{return 'unknown';}
}
