/** The scheduler trigger only drives an independently authorized owner scope.
 * A duplicate period never reaches the economic worker. No account amounts
 * or identities are returned to the external scheduler. */
export type RpcResult={data:any;error?:unknown};
export type Rpc=(name:string,args?:Record<string,unknown>)=>PromiseLike<RpcResult>;
export async function driveRewardsExpiry(rpc:Rpc):Promise<{owners:number;completed:number;held:number;skipped:number;failed:number;expiredLots:number;expiringWithin30Days:number}>{
 const listing=await rpc('list_service_finova_rewards_expiry_users');if(listing.error||!Array.isArray(listing.data))throw Error('Managed rewards scheduler unavailable');
 const out={owners:listing.data.length,completed:0,held:0,skipped:0,failed:0,expiredLots:0,expiringWithin30Days:0};
 for(const row of listing.data){const user=row?.user_id;if(typeof user!=='string'){out.failed++;continue;}
  let claim:RpcResult;try{claim=await rpc('claim_service_finova_job',{p_user:user,p_job:'rewards_expiry'});}catch{out.failed++;continue;}
  if(claim.error){out.failed++;continue;}if(claim.data?.status!=='claimed'){out.skipped++;continue;}const id=claim.data.run_id;if(typeof id!=='string'){out.failed++;continue;}
  try{const run=await rpc('execute_service_finova_rewards_expiry',{p_user:user,p_run:id});const r=run.data;
   if(run.error||!['succeeded','held'].includes(r?.status)||![r.expired_lots,r.expiring_within_30_days].every(n=>Number.isSafeInteger(n)&&n>=0))throw Error('Unconfirmed atomic expiry result');
   if(r.status==='held'){out.held++;continue;}out.completed++;out.expiredLots+=r.expired_lots;out.expiringWithin30Days+=r.expiring_within_30_days;
  }catch{out.failed++;try{await rpc('finish_service_finova_job',{p_user:user,p_run:id,p_job:'rewards_expiry',p_status:'failed',p_reason:'runtime_failure'});}catch{/* Claim remains auditable/stale; never retry an unknown effect. */}}
 }
 return out;
}
