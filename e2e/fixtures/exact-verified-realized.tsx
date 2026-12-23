import React,{useState} from 'react';
import {createRoot} from 'react-dom/client';
import ExactHoldingRealizedEvidence from '../../components/investments/ExactHoldingRealizedEvidence';
import ExactPeriodGrossRealizedReport from '../../components/dashboard/ExactPeriodGrossRealizedReport';
import ExactVerifiedRealizedPanel from '../../components/reconciliation/ExactVerifiedRealizedPanel';
import {PrivacyProvider,usePrivacyMask} from '../../context/PrivacyContext';
import '../../index.css';
const pf='d8888888-8888-8888-8888-888888888888';
function Fixture(){const [r,setR]=useState(0);const {setMaskSensitive}=usePrivacyMask();const portfolios=[{id:pf,name:'Synthetic portfolio'}];return <main className="space-y-3 p-2"><button onClick={()=>setR(x=>x+1)}>Change ledger</button><button onClick={()=>setMaskSensitive(true)}>Mask balances</button><ExactHoldingRealizedEvidence portfolioId={pf} symbols={['FIXTURE','UNKNOWN']} ledgerRevision={r}/><ExactPeriodGrossRealizedReport portfolios={portfolios}/><ExactVerifiedRealizedPanel portfolios={portfolios}/></main>}
createRoot(document.getElementById('root')!).render(<PrivacyProvider><Fixture/></PrivacyProvider>);
