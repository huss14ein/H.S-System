import {useState} from 'react';
import {createRoot} from 'react-dom/client';
import ExactClosedMonetaryCorrectionPanel from '../../components/reconciliation/ExactClosedMonetaryCorrectionPanel';
import ExactVerifiedRealizedPanel from '../../components/reconciliation/ExactVerifiedRealizedPanel';
import {AuthContext} from '../../context/AuthContext';
import {DataContext} from '../../context/DataContext';
import {PrivacyProvider} from '../../context/PrivacyContext';
import {ConfirmActionProvider} from '../../hooks/useConfirmAction';
function Harness(){const [role,setRole]=useState('Admin');return <AuthContext.Provider value={{userRole:role,user:{id:'11111111-1111-1111-1111-111111111111'}} as any}><DataContext.Provider value={{refreshData:async()=>{}} as any}><PrivacyProvider><ConfirmActionProvider><button onClick={()=>setRole('Restricted')}>Switch role</button><ExactClosedMonetaryCorrectionPanel/><ExactVerifiedRealizedPanel portfolios={[{id:'e8888888-8888-8888-8888-888888888888',name:'Synthetic portfolio'}]}/></ConfirmActionProvider></PrivacyProvider></DataContext.Provider></AuthContext.Provider>;}
createRoot(document.getElementById('root')!).render(<Harness/>);
