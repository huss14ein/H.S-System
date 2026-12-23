import React,{useState} from 'react';
import {createRoot} from 'react-dom/client';
import BrokerStatementSnapshotPanel from '../../components/investments/BrokerStatementSnapshotPanel';
import {DataContext} from '../../context/DataContext';
import {AuthContext} from '../../context/AuthContext';
import {ConfirmActionProvider} from '../../hooks/useConfirmAction';
import {appCalendarTodayYmd} from '../../services/reconciliation/constants';
import type {FinancialData} from '../../types';
const bank='22222222-2222-2222-2222-222222222222',card='33333333-3333-3333-3333-333333333333',invest='44444444-4444-4444-4444-444444444444';
const bAnchor='55555555-5555-5555-5555-555555555555',cAnchor='66666666-6666-6666-6666-666666666666',iAnchor='77777777-7777-7777-7777-777777777777';
const pf='88888888-8888-8888-8888-888888888888';
function Harness(){
 const [refreshes,setRefreshes]=useState(0);
 const [role,setRole]=useState('Admin');
 const [readOnly,setReadOnly]=useState(false);
 const data={transactions:[{id:'dddddddd-dddd-dddd-dddd-dddddddddddd',accountId:bank,date:'2025-06-13',description:'Legacy investment contribution',amount:-41.57,category:'Savings & Investments',status:'Approved',type:'expense'}],accounts:[{id:bank,type:'Checking',name:'Fixture bank',balance:730.41,currency:'SAR'},{id:card,type:'Credit',name:'Fixture card',balance:-126.82,currency:'SAR'},{id:invest,type:'Investment',name:'Fixture investing',balance:196.17,currency:'SAR'}],
 investments:[{id:pf,accountId:invest,name:'Fixture portfolio',holdings:[],currency:'USD'}],
 reconciliationAdjustments:[[bank,bAnchor,730.41],[card,cAnchor,-126.82],[invest,iAnchor,196.17]].map(([id,anchor,balance])=>({id:anchor,entityType:'account',entityId:id,mechanism:'reconcile_balance',status:'applied',
 effectiveDate:appCalendarTodayYmd(),actualValue:balance,beforeValue:balance,delta:0,reason:'synthetic fixture'}))} as unknown as FinancialData;
 return <AuthContext.Provider value={{userRole:role,user:{id:'11111111-1111-1111-1111-111111111111'}} as any}><DataContext.Provider value={{data,refreshData:async()=>setRefreshes(x=>x+1)} as any}>
 <ConfirmActionProvider><button onClick={()=>setRole('Restricted')}>Switch fixture to restricted</button>
 <p id="refreshes">{refreshes}</p><button onClick={()=>setReadOnly(true)}>Show dated read-only view</button>{readOnly?<BrokerStatementSnapshotPanel key="read" readOnly/>:<BrokerStatementSnapshotPanel key="write"/>}</ConfirmActionProvider></DataContext.Provider></AuthContext.Provider>;
}
createRoot(document.getElementById('root')!).render(<Harness/>);
