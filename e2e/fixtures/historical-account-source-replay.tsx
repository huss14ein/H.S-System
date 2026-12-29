import React,{useState} from 'react';
import {createRoot} from 'react-dom/client';
import {AuthContext} from '../../context/AuthContext';
import HistoricalAccountSourceReplayPanel from '../../components/reconciliation/HistoricalAccountSourceReplayPanel';
import '../../index.css';
function App(){
 const [admin,setAdmin]=useState(true);
 return <AuthContext.Provider value={{user:{id:'synthetic-user'},userRole:admin?'admin':'viewer'} as any}>
 <div className="p-4"><HistoricalAccountSourceReplayPanel/><button onClick={()=>setAdmin(!admin)}>Switch role</button></div>
 </AuthContext.Provider>;
}
createRoot(document.getElementById('root')!).render(<App/>);
