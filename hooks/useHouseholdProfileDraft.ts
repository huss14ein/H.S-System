import { useCallback, useEffect, useRef, useState, type SetStateAction } from 'react';
import { supabase } from '../services/supabaseClient';
import { HOUSEHOLD_ENGINE_PROFILES, type HouseholdEngineProfile, type HouseholdMonthlyOverride } from '../services/householdBudgetEngine';
import { buildHouseholdProfileSnapshot, persistHouseholdProfileSnapshot, type HouseholdProfileBaseline } from '../services/householdAutoSetup';
type Draft={adults:number;kids:number;overrides:HouseholdMonthlyOverride[];profile:HouseholdEngineProfile;expectedMonthlySalary:number|''};
const defaults=():Draft=>({adults:2,kids:0,overrides:[],profile:'Moderate',expectedMonthlySalary:''});
function draftFrom(raw:Record<string,unknown>|null):Draft {
  const d=defaults();
  if (!raw) return d;
  if (typeof raw.adults==='number'&&Number.isSafeInteger(raw.adults)&&raw.adults>=1) d.adults=raw.adults;
  if (typeof raw.kids==='number'&&Number.isSafeInteger(raw.kids)&&raw.kids>=0) d.kids=raw.kids;
  if (Array.isArray(raw.overrides)) d.overrides=raw.overrides;
  if (typeof raw.profile==='string'&&Object.prototype.hasOwnProperty.call(HOUSEHOLD_ENGINE_PROFILES,raw.profile))d.profile=raw.profile as HouseholdEngineProfile;
  if(typeof raw.expectedMonthlySalary==='number'&&Number.isFinite(raw.expectedMonthlySalary)&&raw.expectedMonthlySalary>0)d.expectedMonthlySalary=raw.expectedMonthlySalary;
  return d;
}
function isSupportedStoredProfile(raw:Record<string,unknown>):boolean {
  if ('adults' in raw && (typeof raw.adults!=='number'||!Number.isSafeInteger(raw.adults)||raw.adults<1))return false;
  if ('kids' in raw && (typeof raw.kids!=='number'||!Number.isSafeInteger(raw.kids)||raw.kids<0))return false;
  if ('profile' in raw && (typeof raw.profile!=='string'||!Object.prototype.hasOwnProperty.call(HOUSEHOLD_ENGINE_PROFILES,raw.profile)))return false;
  if ('expectedMonthlySalary' in raw && raw.expectedMonthlySalary!==null &&
      (typeof raw.expectedMonthlySalary!=='number'||!Number.isFinite(raw.expectedMonthlySalary)||raw.expectedMonthlySalary<=0))return false;
  if ('overrides' in raw && (!Array.isArray(raw.overrides)||raw.overrides.some(o=>!o||typeof o!=='object'||Array.isArray(o))))return false;
  return true;
}
type Status='loading'|'ready'|'saving'|'saved'|'error';
export function useHouseholdProfileDraft(userId:string|undefined) {
  const ownerId=userId??null;
  const [state,setState]=useState<{ownerId:string|null;draft:Draft;baseline:HouseholdProfileBaseline|null;status:Status;message:string}>({ownerId:null,draft:defaults(),baseline:null,status:'loading',message:''});
  const generation=useRef(0);
  const saving=useRef(false);
  const current=state.ownerId===ownerId?state:{ownerId,draft:defaults(),baseline:null,status:'loading' as const,message:''};
  useEffect(()=>{
    const epoch=++generation.current;
    saving.current=false;
    let cached:Record<string,unknown>|null=null;
    if(ownerId)try{const raw=localStorage.getItem(`household-profile:${ownerId}`);if(raw)cached=JSON.parse(raw);}catch{/* local cache optional */}
    setState({ownerId,draft:draftFrom(cached),baseline:null,status:'loading',message:''});
    if(!ownerId||!supabase){setState({ownerId,draft:draftFrom(cached),baseline:null,status:'error',message:'Profile source unavailable; draft only.'});return;}
    void (async()=>{
      try{
        const {data,error}=await supabase.from('household_budget_profiles').select('profile').eq('user_id',ownerId).maybeSingle();
        if(generation.current!==epoch)return;
        if(error)throw new Error('Profile could not be read.');
        const raw=data?.profile??null;
        if(data&&(raw===null||typeof raw!=='object'||Array.isArray(raw)))throw new Error('Invalid profile source.');
        // Existing cloud row is authoritative; local values are only draft defaults for a confirmed missing row.
        const profile=raw as Record<string,unknown>|null;
        if(profile&&!isSupportedStoredProfile(profile))throw new Error('Stored profile is not supported; no save permitted.');
        setState({ownerId,draft:draftFrom(profile??cached),baseline:{ownerId,profile},status:'ready',message:''});
      }catch{
        if(generation.current===epoch)setState({ownerId,draft:draftFrom(cached),baseline:null,status:'error',message:'Profile could not be verified. Reload before saving.'});
      }
    })();
    return()=>{generation.current++;};
  },[ownerId]);
  const change=useCallback(<K extends keyof Draft>(key:K,value:Draft[K]|((prev:Draft[K])=>Draft[K]))=>{
    setState(s=>{
      if(s.ownerId!==ownerId||s.status==='loading'||s.status==='saving')return s;
      const next=typeof value==='function'?(value as (prev:Draft[K])=>Draft[K])(s.draft[key]):value;
      return {...s,draft:{...s.draft,[key]:next},status:s.baseline?'ready':s.status,message:s.baseline?'':s.message};
    });
  },[ownerId]);
  const changed=!!current.baseline&&(current.baseline.profile===null||JSON.stringify(current.draft)!==JSON.stringify(draftFrom(current.baseline.profile)));
  const save=useCallback(async()=>{
    if(!changed||!ownerId||!supabase||!current.baseline||current.baseline.ownerId!==ownerId||saving.current||current.status==='loading'||current.status==='error')return;
    saving.current=true;const epoch=generation.current, baseline=current.baseline;
    setState(s=>({...s,status:'saving',message:''}));
    try{
      if(current.draft.expectedMonthlySalary!==''&&(!Number.isFinite(current.draft.expectedMonthlySalary)||current.draft.expectedMonthlySalary<=0))throw new Error('Invalid salary override; use a positive amount or leave empty.');
      const snapshot=buildHouseholdProfileSnapshot({...current.draft,clearOverrides:false},current.draft.overrides);
      const next=await persistHouseholdProfileSnapshot({snapshot,supabase,ownerId,baseline});
      if(generation.current===epoch)setState(s=>({...s,baseline:next,status:'saved',message:'Profile saved.'}));
    }catch(e){
      if(generation.current===epoch)setState(s=>({...s,baseline:null,status:'error',message:e instanceof Error?e.message:'Save failed. Reload before trying again.'}));
    }finally{if(generation.current===epoch)saving.current=false;}
  },[ownerId,current,changed]);
  return {
    householdAdults:current.draft.adults,householdKids:current.draft.kids,householdOverrides:current.draft.overrides,engineProfile:current.draft.profile,expectedMonthlySalary:current.draft.expectedMonthlySalary,
    setHouseholdAdults:(v:SetStateAction<number>)=>change('adults',v),setHouseholdKids:(v:SetStateAction<number>)=>change('kids',v),setHouseholdOverrides:(v:SetStateAction<HouseholdMonthlyOverride[]>)=>change('overrides',v),setEngineProfile:(v:SetStateAction<HouseholdEngineProfile>)=>change('profile',v),setExpectedMonthlySalary:(v:SetStateAction<number|''>)=>change('expectedMonthlySalary',v),
    ready:current.status!=='loading',canSave:changed&&current.status==='ready',status:current.status,message:current.message,save,
  };
}
