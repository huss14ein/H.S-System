import {useContext,useEffect,useState} from 'react';
import {AuthContext} from '../context/AuthContext';
import {supabase} from '../services/supabaseClient';
export const activeSalaryPlanChanged='finova:active-salary-plan-changed';
export const riyadhToday=()=>new Intl.DateTimeFormat('en-CA',{timeZone:'Asia/Riyadh',year:'numeric',month:'2-digit',day:'2-digit'}).format(new Date());
/** An active plan or a held active-plan revision must not expose legacy plan edit controls. */
export function useCurrentActiveSalaryPlan(){
 const auth=useContext(AuthContext),uid=auth?.user?.id,owner=!!uid&&auth?.isAdmin===true;
 const [record,setRecord]=useState<{uid:string;active:boolean}|null>(null),[nonce,setNonce]=useState(0);
 useEffect(()=>{
  const change=()=>setNonce(n=>n+1);window.addEventListener(activeSalaryPlanChanged,change);return()=>window.removeEventListener(activeSalaryPlanChanged,change);
 },[]);
 useEffect(()=>{
  if(!uid||!owner||!supabase)return;
  let cancelled=false;
  void supabase.rpc('read_my_active_salary_policy_status').then(({data,error})=>{
   if(cancelled||error)return;
   if(data?.status==='active_policy'||data?.status==='held'||data?.status==='no_active_plan')setRecord({uid,active:data.status!=='no_active_plan'});
  });
  return()=>{cancelled=true};
 },[uid,owner,nonce]);
 return owner&&record?.uid===uid&&record.active===true;
}

export type DatedSalaryCategoryPolicy={status:'active_policy'|'no_active_plan'|'held'|'pending'|'unavailable';categories:string[]};
const pendingDatedPolicy:DatedSalaryCategoryPolicy={status:'pending',categories:[]};
const noDatedPolicy:DatedSalaryCategoryPolicy={status:'no_active_plan',categories:[]};
export function useDatedSalaryCategoryPolicy(date:string,enabled:boolean):DatedSalaryCategoryPolicy{
 const auth=useContext(AuthContext),uid=auth?.user?.id,owner=!!uid&&auth?.isAdmin===true;
 const [state,setState]=useState<{uid:string;date:string;policy:DatedSalaryCategoryPolicy}|null>(null),[nonce,setNonce]=useState(0);
 useEffect(()=>{const change=()=>setNonce(n=>n+1);window.addEventListener(activeSalaryPlanChanged,change);return()=>window.removeEventListener(activeSalaryPlanChanged,change);},[]);
 useEffect(()=>{
  if(!enabled||!owner||!uid||!supabase||!/^\d{4}-\d{2}-\d{2}$/.test(date))return;
  let cancelled=false;void supabase.rpc('read_my_salary_budget_category_policy',{p_date:date}).then(({data,error})=>{
   if(cancelled)return;const labels=Array.isArray(data?.categories)?data.categories.filter((c:unknown):c is string=>typeof c==='string'&&!!c.trim()):[];
   const status=error?'unavailable':data?.status==='active_policy'&&labels.length?'active_policy':data?.status==='no_active_plan'?'no_active_plan':data?.status==='held'?'held':'unavailable';
   setState({uid,date,policy:{status,categories:labels}});
  });return()=>{cancelled=true};
 },[uid,owner,enabled,date,nonce]);
 if(!enabled||!owner)return noDatedPolicy;
 return state?.uid===uid&&state?.date===date?state.policy:pendingDatedPolicy;
}
