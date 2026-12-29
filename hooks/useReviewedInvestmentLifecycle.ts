import {useEffect,useRef,useState} from 'react';
import {supabase} from '../services/supabaseClient';
import {exactInvestmentReviewReadback,type InvestmentReviewIntent} from '../services/investmentReviewReadback';
type Row=Record<string,unknown>;
type Names={read:string;commit:string;void:string};
export function useReviewedInvestmentLifecycle(names:Names,allowEdit:boolean){
 const [data,setData]=useState<Row[]|null>(null),[busy,setBusy]=useState(false),[pending,setPending]=useState(false),[msg,setMsg]=useState(''),[reason,setReason]=useState('');
 const lock=useRef(false),pendingRef=useRef<InvestmentReviewIntent|null>(null),alive=useRef(true);
 const read=async()=>{if(!supabase)return null;const r=await supabase.rpc(names.read);if(!alive.current)return null;if(r.error||!Array.isArray(r.data)||!r.data.every((x:unknown)=>x&&typeof x==='object')){setData(null);return null;}const rows=r.data as Row[];setData(rows);return rows;};
 const verify=(rows:Row[]|null,intent:InvestmentReviewIntent)=>{
  if(rows&&exactInvestmentReviewReadback(rows,intent)){pendingRef.current=null;setPending(false);setMsg(intent.reverse?'Source review reversal verified; original retained.':'Exact reviewed scope accepted and verified; no financial posting.');return true;}
  return false;
 };
 const refresh=async()=>{if(lock.current)return;lock.current=true;setBusy(true);try{const result=await read();if(!alive.current)return;if(pendingRef.current&&!verify(result,pendingRef.current))setMsg('Previous review action remains unconfirmed. Refresh source history; do not repeat the request.');else if(!result)setMsg('Source review unavailable.');}catch{if(alive.current)setMsg('Source review unavailable.');}finally{lock.current=false;if(alive.current)setBusy(false);}};
 useEffect(()=>{alive.current=true;void refresh();return()=>{alive.current=false;};},[names.read]);
 const change=async(r:Row,reverse:boolean)=>{
  if(!allowEdit||!supabase||lock.current||pendingRef.current||typeof r.id!=='string'||typeof r.digest!=='string'||r.financial_posting!==false)return;
  if(reverse?r.review_status!=='committed':r.review_status!=='awaiting_owner')return;
  if(reverse&&!reason.trim()){setMsg('Explain the source review correction.');return;}
  if(!window.confirm(reverse?'Void the reviewed scope only? Original source evidence remains.':'Accept this independently reviewed source scope? No money, cash payment or trading order will be moved.'))return;
  const intent:InvestmentReviewIntent={id:r.id,digest:r.digest,reverse,reason:reason.trim()};lock.current=true;pendingRef.current=intent;setPending(true);setBusy(true);setMsg('');
  try{const reply=reverse?await supabase.rpc(names.void,{p_id:r.id,reason:intent.reason,confirmed:true}):await supabase.rpc(names.commit,{p_id:r.id,dg:r.digest,confirmed:true});
   const result=await read();if(!alive.current)return;
   if(!verify(result,intent)){
    if(reply.error?.code&&/^P0001$|^22[0-9A-Z]{3}$|^23[0-9A-Z]{3}$/.test(reply.error.code)&&result){
      const original=result.filter(row=>row.id===intent.id&&row.digest===intent.digest&&row.review_status===(reverse?'committed':'awaiting_owner'));
      if(original.length===1){pendingRef.current=null;setPending(false);setMsg('Server rejected the action; the original source status remains unchanged. Review before retry.');return;}
    }
    setMsg('Outcome not verified. Refresh the original source status before another request.');
   }
  }catch{if(alive.current)setMsg('Outcome not verified. Refresh the original source status before another request.');}
  finally{lock.current=false;if(alive.current)setBusy(false);}
 };
 return {data,busy,pending,msg,reason,setReason,change,refresh};
}
