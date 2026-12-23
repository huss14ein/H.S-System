import {useState} from 'react';
import {createRoot} from 'react-dom/client';
import {AuthContext} from '../../context/AuthContext';
import {DataContext} from '../../context/DataContext';
import {ConfirmActionProvider} from '../../hooks/useConfirmAction';
import {PrivacyProvider,usePrivacyMask} from '../../context/PrivacyContext';
import VerifiedNativeCapitalMembershipPanel from '../../components/reconciliation/VerifiedNativeCapitalMembershipPanel';
function Harness(){const [role,setRole]=useState('Admin');const u='11111111-1111-4111-8111-111111111111',a='33333333-3333-4333-8333-333333333333';const data={accounts:[{id:a,user_id:u,type:'Investment',currency:'SAR',name:'Synthetic broker',balance:432.17},{id:'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',type:'Investment',currency:'SAR',owner:'Other owner',name:'Unrelated'}]};return <AuthContext.Provider value={{userRole:role,user:{id:u}} as any}><DataContext.Provider value={{data} as any}><PrivacyProvider><ConfirmActionProvider><Mask/><button onClick={()=>setRole('Restricted')}>Switch role</button><VerifiedNativeCapitalMembershipPanel/></ConfirmActionProvider></PrivacyProvider></DataContext.Provider></AuthContext.Provider>;}
function Mask(){const p=usePrivacyMask();return <button onClick={()=>p.setMaskSensitive(!p.maskSensitive)}>Toggle privacy</button>;}
createRoot(document.getElementById('root')!).render(<Harness/>);
