import React,{useState} from 'react';
import {createRoot} from 'react-dom/client';
import HistoricalDividendRestorePanel from '../../components/HistoricalDividendRestorePanel';
import {DataContext} from '../../context/DataContext';
import {AuthContext} from '../../context/AuthContext';
import {ConfirmActionProvider} from '../../hooks/useConfirmAction';
import {appCalendarTodayYmd} from '../../services/reconciliation/constants';
import type {FinancialData} from '../../types';
const account='22222222-2222-2222-2222-222222222222';
const portfolio='33333333-3333-3333-3333-333333333333';
const anchor='44444444-4444-4444-4444-444444444444';
function Harness(){
 const [refreshes,setRefreshes]=useState(0);
 const [role,setRole]=useState('Admin');
 const data={accounts:[{id:account,type:'Investment',name:'Synthetic Broker',balance:1234.56,currency:'SAR'}],
 investments:[{id:portfolio,accountId:account,name:'Synthetic Portfolio',holdings:[],currency:'SAR'}],
 reconciliationAdjustments:[{id:anchor,entityType:'account',entityId:account,mechanism:'reconcile_balance',status:'applied',
 effectiveDate:appCalendarTodayYmd(),actualValue:1234.56,beforeValue:1200,delta:34.56,reason:'verified fixture'}]} as unknown as FinancialData;
 return <AuthContext.Provider value={{userRole:role} as any}><DataContext.Provider value={{data,refreshData:async()=>setRefreshes(x=>x+1)} as any}>
 <ConfirmActionProvider><button onClick={()=>setRole('Restricted')}>Switch fixture to restricted</button>
 <p id="refreshes">{refreshes}</p><HistoricalDividendRestorePanel/></ConfirmActionProvider></DataContext.Provider></AuthContext.Provider>;
}
createRoot(document.getElementById('root')!).render(<Harness/>);
