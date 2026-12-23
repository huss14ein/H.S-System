import React,{useState,useMemo} from 'react';import {createRoot} from 'react-dom/client';
import {AuthContext} from '../../context/AuthContext';import {DataContext} from '../../context/DataContext';import {ConfirmActionProvider} from '../../hooks/useConfirmAction';
import VerifiedCardPaymentDatePanel from '../../components/reconciliation/VerifiedCardPaymentDatePanel';import {appCalendarTodayYmd} from '../../services/reconciliation/constants';
const id=(n:number)=>`00000000-0000-4000-8000-${String(n).padStart(12,'0')}`;
const uid=id(100),version='2025-01-01T00:00:00.123456Z',nextVersion='2025-01-02T00:00:00.234567Z',today=appCalendarTodayYmd();
const accountPlan=[{id:id(1),balance:'100.01',expected_updated_at:version,anchor_id:id(4)},{id:id(2),balance:'-20.00',expected_updated_at:version,anchor_id:id(5)}];
const groupPlan={group_id:id(6),debit_id:id(7),credit_id:id(8),debit_account:id(1),credit_account:id(2),amount:'10.01',bank_amount:'-10.01',card_amount:'10.01',bank_hash:'a'.repeat(64),card_hash:'b'.repeat(64),bank_posted_date:'2025-01-01',card_transaction_date:'2025-01-01',card_posted_date:'2025-01-01',debit_old_date:'2025-01-03',credit_old_date:'2025-01-03',debit_updated_at:version,credit_updated_at:version};
const plan={p_batch:id(9),p_accounts:accountPlan,p_groups:[groupPlan]};
const reverse={p_reversal:id(10),p_batch:id(9),p_accounts:accountPlan,p_expected_versions:{[id(7)]:nextVersion,[id(8)]:nextVersion}};
(globalThis as any).__fixturePlans={plan,reverse};
function Harness(){
 const [role,setRole]=useState('Admin'),[rpcCount,setRpcCount]=useState(0),[reads,setReads]=useState(0),[refresh,setRefresh]=useState(0);
 const client=useMemo(()=>{
  const accounts=accountPlan.map((a,i)=>({...a,updated_at:version,type:i===0?'Checking':'Credit',user_id:uid,currency:'SAR',owner:null}));
  const anchors=accountPlan.map(a=>({id:a.anchor_id,user_id:uid,entity_type:'account',entity_id:a.id,mechanism:'reconcile_balance',status:'applied',effective_date:today,actual_value:a.balance,reversed_by_adjustment_id:null}));
  let rows=[{id:groupPlan.debit_id,accountId:groupPlan.debit_account,transferGroupId:groupPlan.group_id,transferRole:'principal_out',type:'expense',amount:groupPlan.bank_amount,date:groupPlan.debit_old_date},{id:groupPlan.credit_id,accountId:groupPlan.credit_account,transferGroupId:groupPlan.group_id,transferRole:'principal_in',type:'income',amount:groupPlan.card_amount,date:groupPlan.credit_old_date}].map(x=>({...x,user_id:uid,updated_at:version,category:'Transfer',status:'Approved',note:null,historical_transfer_restoration_id:null,historical_false_transfer_reclassification_id:null,reconciliation_adjustment_id:null}));
  let audit:any[]=[];
  return {from:(table:string)=>{
   let filters:((r:any)=>boolean)[]=[];const original=()=>table==='accounts'?accounts:table==='reconciliation_adjustments'?anchors:table==='period_locks'?[]:table==='transactions'?rows:table==='verified_card_payment_date_groups'?audit:[];
   const selected=()=>{setReads(x=>x+1);return original().filter(r=>filters.every(f=>f(r)));};
   const q:any={select:()=>q,eq:(k:string,v:any)=>{filters.push(r=>String(r[k])===String(v));return q;},is:(k:string,v:any)=>{filters.push(r=>r[k]===v);return q;},in:(k:string,vs:any[])=>{filters.push(r=>vs.includes(r[k]));return q;},maybeSingle:async()=>{const r=selected();return {data:r.length===1?r[0]:null,error:r.length>1?{message:'Multiple rows'}:null};},then:(resolve:any,reject:any)=>Promise.resolve({data:selected(),error:null}).then(resolve,reject)};return q;
  },rpc:async(name:string,p:any)=>{
   setRpcCount(x=>x+1);if(name==='apply_verified_card_payment_dates'){if(JSON.stringify(p)!==JSON.stringify(plan))throw Error('Unexpected fixture apply plan');audit=[{user_id:uid,batch_id:plan.p_batch,group_id:groupPlan.group_id,debit_id:groupPlan.debit_id,credit_id:groupPlan.credit_id,debit_account:groupPlan.debit_account,credit_account:groupPlan.credit_account,posted_date:groupPlan.bank_posted_date,before_debit:{date:groupPlan.debit_old_date},before_credit:{date:groupPlan.credit_old_date}}];rows=rows.map(x=>({...x,date:groupPlan.bank_posted_date,updated_at:nextVersion}));}
   else if(name==='reverse_verified_card_payment_dates'){if(JSON.stringify(p)!==JSON.stringify(reverse))throw Error('Unexpected fixture reversal plan');rows=rows.map(x=>({...x,date:groupPlan.debit_old_date,updated_at:version}));}
   else throw Error('Unexpected RPC');return {data:{ok:true,groups:1,cash_delta:0},error:null};
  }} as any;
 },[]);
 return <AuthContext.Provider value={{userRole:role,user:{id:uid}} as any}><DataContext.Provider value={{refreshData:async()=>setRefresh(x=>x+1)} as any}><ConfirmActionProvider><button onClick={()=>setRole('Restricted')}>Switch fixture to restricted</button><p id="rpc">{rpcCount}</p><p id="reads">{reads}</p><p id="refresh">{refresh}</p><VerifiedCardPaymentDatePanel client={client}/></ConfirmActionProvider></DataContext.Provider></AuthContext.Provider>;
}
createRoot(document.getElementById('root')!).render(<Harness/>);
