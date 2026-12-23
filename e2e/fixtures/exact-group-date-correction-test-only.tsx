import {useState} from 'react';
import {createRoot} from 'react-dom/client';
import ReconciliationAuditPanel from '../../components/reconciliation/ReconciliationAuditPanel';
import {AuthContext} from '../../context/AuthContext';
import {DataContext} from '../../context/DataContext';
import {PrivacyProvider} from '../../context/PrivacyContext';
import {ConfirmActionProvider} from '../../hooks/useConfirmAction';
function Harness(){const [role,setRole]=useState('Admin');return <AuthContext.Provider value={{userRole:role,user:{id:'11111111-1111-1111-1111-111111111111'}} as any}><DataContext.Provider value={{refreshData:async()=>{},data:{accounts:[{id:'e4444444-4444-4444-4444-444444444444',name:'Synthetic account',type:'Investment',currency:'SAR'}],investments:[{id:'e8888888-8888-8888-8888-888888888888',accountId:'e4444444-4444-4444-4444-444444444444',name:'Synthetic portfolio',currency:'USD',holdings:[]}],transactions:[],investmentTransactions:[],reconciliationAdjustments:[],reconciliationAuditEvents:[],reconciliationRuns:[],holdings:[]}} as any}><PrivacyProvider><ConfirmActionProvider><button onClick={()=>setRole('Restricted')}>Switch role</button><ReconciliationAuditPanel/></ConfirmActionProvider></PrivacyProvider></DataContext.Provider></AuthContext.Provider>;}
createRoot(document.getElementById('root')!).render(<Harness/>);
