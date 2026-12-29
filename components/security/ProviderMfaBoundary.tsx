import {useContext,useEffect,useState,type ReactNode} from 'react';
import {AuthContext} from '../../context/AuthContext';
import {supabase} from '../../services/supabaseClient';
import {assertProviderSessionBoundary,providerMfaReleaseEnabled,readProviderMfaStatus,verifyProviderTotp,type ProviderMfaStatus} from '../../services/providerMfa';
export default function ProviderMfaBoundary({children}:{children:ReactNode}){
 const auth=useContext(AuthContext),uid=auth?.user?.id,token=auth?.session?.access_token;
 const [state,setState]=useState<{token:string,status:ProviderMfaStatus,allowed:boolean}|null>(null);
 const [error,setError]=useState(''),[nonce,setNonce]=useState(0),[code,setCode]=useState(''),[factor,setFactor]=useState(''),[busy,setBusy]=useState(false);
 useEffect(()=>{if(!providerMfaReleaseEnabled||!uid||!token||!supabase)return;let current=true;const client=supabase;
   setError('');setCode('');setBusy(false);
   void (async()=>{try{const status=await readProviderMfaStatus(client,uid,token);const allow=!status.required||status.current==='aal2';
       if(allow)await assertProviderSessionBoundary(client);if(!current)return;setState({token,status,allowed:allow});setFactor(status.factors.find(x=>x.factor_type==='totp'&&x.status==='verified')?.id??'');
       if(allow)void auth?.refetchApprovalStatus();
   }catch(e){if(current){setState(null);setError(e instanceof Error?e.message:'Session verification unavailable.');}}})();
   return ()=>{current=false;};
 },[uid,token,nonce]);
 if(!providerMfaReleaseEnabled||!uid)return <>{children}</>;
 if(state&&state.token===token&&state.allowed)return <>{children}</>;
 const options=state&&state.token===token?state.status.factors.filter(x=>x.factor_type==='totp'&&x.status==='verified'):[];
 const verify=async()=>{if(!uid||!factor||!supabase||busy)return;setBusy(true);setError('');try{await verifyProviderTotp(supabase,uid,factor,code);setCode('');setNonce(n=>n+1);}catch(e){setError(e instanceof Error?e.message:'Verification unavailable.');}finally{setBusy(false);}};
 return <main className="min-h-screen flex items-center justify-center p-5 bg-gray-50"><section className="w-full max-w-md bg-white rounded-2xl shadow p-5" aria-label="Authenticator verification">
   <h1 className="text-xl font-semibold">Secure sign-in</h1>
   {options.length>0?<><p>Verify with your enrolled authenticator app before opening financial data.</p><label className="block mt-3">Authenticator<select className="input-base w-full" value={factor} onChange={e=>setFactor(e.target.value)}>{options.map(x=><option key={x.id} value={x.id}>{x.friendly_name||'Authenticator app'}</option>)}</select></label><label className="block mt-3">Authenticator code<input className="input-base w-full" autoComplete="one-time-code" inputMode="numeric" maxLength={6} value={code} onChange={e=>setCode(e.target.value)} /></label><button className="btn-primary mt-3" disabled={busy||!/^\d{6}$/.test(code)} onClick={verify}>Verify authenticator</button></>:<p>{state&&state.token===token&&state.status.required?'No supported verified authenticator app is available. Contact account support.':'Checking secure session…'}</p>}
   {error&&<p role="alert" className="text-red-700">{error}</p>}<div className="flex gap-3 mt-4"><button className="btn-outline" onClick={()=>setNonce(n=>n+1)} disabled={busy}>Retry secure session</button><button className="btn-outline" onClick={()=>void auth?.logout()}>Sign out</button></div>
 </section></main>;
}
