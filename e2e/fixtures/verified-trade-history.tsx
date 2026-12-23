import React,{useState} from 'react';
import {createRoot} from 'react-dom/client';
import VerifiedTradeHistoryRepairPanel from '../../components/reconciliation/VerifiedTradeHistoryRepairPanel';
import {DataContext} from '../../context/DataContext';
import {AuthContext} from '../../context/AuthContext';
import {ConfirmActionProvider} from '../../hooks/useConfirmAction';
function Harness(){
 const [role,setRole]=useState('Admin');
 return <AuthContext.Provider value={{userRole:role} as any}><DataContext.Provider value={{refreshData:async()=>{}} as any}><ConfirmActionProvider><button onClick={()=>setRole('Restricted')}>Switch fixture to restricted</button><VerifiedTradeHistoryRepairPanel/></ConfirmActionProvider></DataContext.Provider></AuthContext.Provider>;
}
createRoot(document.getElementById('root')!).render(<Harness/>);
