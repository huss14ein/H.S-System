/** Daily source-backed rewards scan. An external scheduler is not installed by this code.
 * Existing rewards_lots.quantity_remaining and its original earn ledger are
 * checked atomically by the owner-scoped SQL worker. No legacy earn fallback. */
import {createClient} from 'https://esm.sh/@supabase/supabase-js@2.49.1';
import {driveRewardsExpiry} from './trigger.ts';
const cors={'Cache-Control':'no-store'};
const response=(body:unknown,status=200)=>new Response(JSON.stringify(body),{status,headers:{...cors,'Content-Type':'application/json'}});
Deno.serve(async(req)=>{
 if(req.method!=='POST')return response({ok:false,error:'Method not allowed'},405);
 const expectedSecret=Deno.env.get('REWARDS_EXPIRY_SCAN_SECRET');const provided=req.headers.get('x-rewards-expiry-secret');
 if(!expectedSecret||!provided||provided!==expectedSecret)return response({ok:false,error:'Unauthorized'},401);
 try{const url=Deno.env.get('SUPABASE_URL')??'',key=Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')??'';if(!url||!key)return response({ok:false,error:'Missing env'},503);
  const admin=createClient(url,key);const result=await driveRewardsExpiry((name,args)=>admin.rpc(name,args));
  return response({ok:result.failed===0,...result,autoExpired:result.expiredLots,scannedAt:new Date().toISOString()},result.failed?503:200);
 }catch{return response({ok:false,error:'Managed atomic rewards scan unavailable; no fallback executed'},503);}
});
