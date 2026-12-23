import {useState} from 'react';
import {createRoot} from 'react-dom/client';
import {AuthContext} from '../../context/AuthContext';
import {DataContext} from '../../context/DataContext';
import {ConfirmActionProvider} from '../../hooks/useConfirmAction';
import {PrivacyProvider,usePrivacyMask} from '../../context/PrivacyContext';
import VerifiedBrokerMarkOnlyPanel from '../../components/investments/VerifiedBrokerMarkOnlyPanel';
const uid='11111111-1111-4111-8111-111111111111',account='33333333-3333-4333-8333-333333333333',portfolio='44444444-4444-4444-8444-444444444444';
function Mask(){const p=usePrivacyMask();return <button onClick={()=>p.setMaskSensitive(!p.maskSensitive)}>Toggle privacy</button>;}
function Harness(){const [role,setRole]=useState('Admin');const data={accounts:[{id:account,name:'Synthetic account',type:'Investment',currency:null,balance:128.75}],investments:[{id:portfolio,accountId:account,name:'Synthetic portfolio',currency:'SAR',holdings:[]}]};return <AuthContext.Provider value={{userRole:role,user:{id:uid}} as any}><DataContext.Provider value={{data} as any}><PrivacyProvider><ConfirmActionProvider><Mask/><button onClick={()=>setRole('Restricted')}>Restrict fixture</button><VerifiedBrokerMarkOnlyPanel/></ConfirmActionProvider></PrivacyProvider></DataContext.Provider></AuthContext.Provider>;}
createRoot(document.getElementById('root')!).render(<Harness/>);
