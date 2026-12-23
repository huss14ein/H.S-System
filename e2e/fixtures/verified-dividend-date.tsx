import React,{useState} from 'react';
import {createRoot} from 'react-dom/client';
import VerifiedDividendDateCorrectionPanel from '../../components/VerifiedDividendDateCorrectionPanel';
import {DataContext} from '../../context/DataContext';
import {AuthContext} from '../../context/AuthContext';
import {ConfirmActionProvider} from '../../hooks/useConfirmAction';
function Harness(){
 const [refreshes,setRefreshes]=useState(0),[role,setRole]=useState('Admin');
 return <AuthContext.Provider value={{userRole:role,user:{id:'11111111-1111-1111-1111-111111111111'}} as any}><DataContext.Provider value={{refreshData:async()=>setRefreshes(x=>x+1)} as any}>
 <ConfirmActionProvider><button onClick={()=>setRole('Restricted')}>Switch fixture to restricted</button><p id="refreshes">{refreshes}</p><VerifiedDividendDateCorrectionPanel/></ConfirmActionProvider></DataContext.Provider></AuthContext.Provider>;
}
createRoot(document.getElementById('root')!).render(<Harness/>);
