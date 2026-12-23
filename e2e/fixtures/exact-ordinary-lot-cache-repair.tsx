import {useState} from 'react';
import {createRoot} from 'react-dom/client';
import ExactOrdinaryLotCacheRepairPanel from '../../components/reconciliation/ExactOrdinaryLotCacheRepairPanel';
import {AuthContext} from '../../context/AuthContext';
import {DataContext} from '../../context/DataContext';
import {PrivacyProvider} from '../../context/PrivacyContext';
import {ConfirmActionProvider} from '../../hooks/useConfirmAction';
function Harness(){const [role,setRole]=useState('Admin');return <AuthContext.Provider value={{userRole:role,user:{id:'11111111-1111-1111-1111-111111111111'}} as any}><DataContext.Provider value={{refreshData:async()=>{}} as any}><PrivacyProvider><ConfirmActionProvider><button onClick={()=>setRole('Restricted')}>Switch role</button><ExactOrdinaryLotCacheRepairPanel/></ConfirmActionProvider></PrivacyProvider></DataContext.Provider></AuthContext.Provider>;}
createRoot(document.getElementById('root')!).render(<Harness/>);
