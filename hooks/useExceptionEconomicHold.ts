import {useEffect,useState} from 'react';
import {supabase} from '../services/supabaseClient';
import {isExceptionalNeutral} from '../services/transactionFilters';
import type {FinancialData} from '../types';
export function requiresExceptionalRecognitionReview(data?:FinancialData|null):boolean{return !!data?.transactions?.some(t=>t.status==='Approved'&&isExceptionalNeutral(t));}
export function exceptionEconomicStatusHeld(rows:unknown):boolean{
 if(!Array.isArray(rows))return true;
 return rows.some(r=>!r||typeof r!=='object'||!['reviewed','applied','reversed'].includes(r.status)||typeof r.unvalued_principal_held!=='boolean'||typeof r.unresolved_recognition_held!=='boolean'||r.unvalued_principal_held||r.unresolved_recognition_held);
}
/** Never suppress accounts/source evidence; only block unsupported aggregate valuation. */
export function useExceptionEconomicHold(uid:string|null|undefined,data?:FinancialData|null):boolean{
 const required=requiresExceptionalRecognitionReview(data);const [state,setState]=useState<{owner:string;held:boolean}|null>(null);
 const signature=required?(data?.transactions??[]).filter(t=>isExceptionalNeutral(t)).map(t=>t.id+'|'+t.amount+'|'+t.category).sort().join(';'):'';
 useEffect(()=>{let active=true;setState(null);if(uid&&required&&supabase)void Promise.resolve(supabase.rpc('exception_economic_status')).then(({data,error})=>{if(active)setState({owner:uid,held:!!error||!Array.isArray(data)||data.length===0||exceptionEconomicStatusHeld(data)});}).catch(()=>{if(active)setState({owner:uid,held:true});});return()=>{active=false;};},[uid,required,signature,data?.transactions?.length]);
 return required&&(!state||state.owner!==uid||state.held);
}
