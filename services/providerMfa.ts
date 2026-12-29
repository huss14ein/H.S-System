import type { SupabaseClient } from '@supabase/supabase-js';
export const providerMfaReleaseEnabled = import.meta.env.VITE_FINOVA_PROVIDER_MFA === 'true';
export type ProviderFactor = { id: string; friendly_name?: string; factor_type: string; status: string };
export type ProviderMfaStatus = { current: 'aal1'|'aal2'; required: boolean; factors: ProviderFactor[] };
const err=()=>new Error('Authentication provider could not confirm this session. Retry or sign out.');
export async function readProviderMfaStatus(client: SupabaseClient,userId: string,token: string): Promise<ProviderMfaStatus> {
  const check=await client.auth.mfa.getAuthenticatorAssuranceLevel(token);
  if(check.error||!check.data||!['aal1','aal2'].includes(check.data.currentLevel??''))throw err();
  const {data:{session}}=await client.auth.getSession();
  if(!session||session.user.id!==userId||session.access_token!==token)throw err();
  const result=await client.auth.mfa.listFactors();
  const active=await client.auth.getSession();
  if(result.error||!result.data||active.data.session?.user.id!==userId||active.data.session?.access_token!==token)throw err();
  const factors=result.data.all.map(f=>({id:f.id,friendly_name:f.friendly_name,factor_type:f.factor_type,status:f.status}));
  const current=check.data.currentLevel as 'aal1'|'aal2';
  const required=factors.some(f=>f.status==='verified')||check.data.nextLevel==='aal2';
  return {current,required,factors};
}
export async function assertProviderSessionBoundary(client: SupabaseClient):Promise<void>{
  const {data,error}=await client.rpc('read_finova_auth_boundary');
  if(error||data!==true)throw err();
}
export async function verifyProviderTotp(client:SupabaseClient,userId:string,factorId:string,code:string):Promise<void>{
  if(!/^\d{6}$/.test(code))throw new Error('Enter the six-digit authenticator code.');
  const before=await client.auth.getSession();if(before.data.session?.user.id!==userId)throw err();
  const list=await client.auth.mfa.listFactors();if(list.error||!list.data?.all.some(f=>f.id===factorId&&f.factor_type==='totp'))throw err();
  const challenge=await client.auth.mfa.challenge({factorId});if(challenge.error||!challenge.data)throw new Error('Authenticator challenge unavailable. Retry.');
  if((await client.auth.getSession()).data.session?.user.id!==userId)throw err();
  const verify=await client.auth.mfa.verify({factorId,challengeId:challenge.data.id,code});
  if(verify.error)throw new Error('Code not verified. Try a new authenticator code.');
  const active=(await client.auth.getSession()).data.session;
  if(!active||active.user.id!==userId)throw err();
  const state=await readProviderMfaStatus(client,userId,active.access_token);
  if(state.current!=='aal2'||!state.factors.some(f=>f.id===factorId&&f.status==='verified'))throw err();
  await assertProviderSessionBoundary(client);
}
