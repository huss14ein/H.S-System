import React,{useState} from 'react';
import {createRoot} from 'react-dom/client';
import HistoricalCapitalBundlePanel from '../../components/reconciliation/HistoricalCapitalBundlePanel';
import {DataContext} from '../../context/DataContext';
import {AuthContext} from '../../context/AuthContext';
import {ConfirmActionProvider} from '../../hooks/useConfirmAction';
import {appCalendarTodayYmd} from '../../services/reconciliation/constants';
import type {FinancialData} from '../../types';
const bank='22222222-2222-2222-2222-222222222222',invest='44444444-4444-4444-4444-444444444444',snb='16161616-1616-1616-1616-161616161616';
const bAnchor='55555555-5555-5555-5555-555555555555',iAnchor='77777777-7777-7777-7777-777777777777',sAnchor='17171717-1717-1717-1717-171717171717';
const pf='88888888-8888-8888-8888-888888888888',fi='12121212-1212-1212-1212-121212121212',fb='13131313-1313-1313-1313-131313131313',legacy='dddddddd-dddd-dddd-dddd-dddddddddddd';
function Harness(){
 const [role,setRole]=useState('Admin');
 const data={accounts:[{id:bank,type:'Checking',name:'Fixture bank',balance:730.41,currency:'SAR'},{id:invest,type:'Investment',name:'Fixture investing',balance:196.17,currency:'SAR'},{id:snb,type:'Checking',name:'Fixture second bank',balance:0,currency:'SAR'}],
 investments:[{id:pf,accountId:invest,name:'Fixture portfolio',holdings:[],currency:'SAR'}],
 transactions:[{id:fb,accountId:bank,date:'2025-09-15',description:'Legacy false receipt',amount:27.89,type:'income',category:'Transfer',status:'Approved',transferRole:'principal_in'},{id:legacy,accountId:bank,date:'2025-06-13',description:'Legacy investment contribution',amount:-41.57,category:'Savings & Investments',status:'Approved',type:'expense'}],
 investmentTransactions:[{id:fi,accountId:invest,portfolioId:pf,date:'2025-09-15',type:'withdrawal',symbol:'CASH',quantity:0,price:0,total:27.89,currency:'SAR'}],
 reconciliationAdjustments:[[bank,bAnchor,730.41],[invest,iAnchor,196.17],[snb,sAnchor,0]].map(([id,anchor,balance])=>({id:anchor,entityType:'account',entityId:id,mechanism:'reconcile_balance',status:'applied',effectiveDate:appCalendarTodayYmd(),actualValue:balance,beforeValue:balance,delta:0,reason:'synthetic fixture'}))} as unknown as FinancialData;
 return <AuthContext.Provider value={{userRole:role} as any}><DataContext.Provider value={{data,refreshData:async()=>{}} as any}>
 <ConfirmActionProvider><button onClick={()=>setRole('Restricted')}>Switch fixture to restricted</button><HistoricalCapitalBundlePanel/></ConfirmActionProvider></DataContext.Provider></AuthContext.Provider>;
}
createRoot(document.getElementById('root')!).render(<Harness/>);

