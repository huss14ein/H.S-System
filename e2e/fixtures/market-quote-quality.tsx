import React,{useState} from 'react';
import {createRoot} from 'react-dom/client';
import {AuthContext} from '../../context/AuthContext';
import {PrivacyProvider,usePrivacyMask} from '../../context/PrivacyContext';
import {attachFinnhubQuoteEvidence,verifiedUsMarketObservation} from '../../services/verifiedQuoteAlerts';
import {publishMarketQuoteQuality} from '../../services/marketQuoteQualityStore';
import MarketQuoteQualityPanel from '../../components/investments/MarketQuoteQualityPanel';
const t=Math.floor(Date.now()/1000)*1000;
function direct(s:string,p:number,at:number){const r={price:p,change:0,changePercent:0};attachFinnhubQuoteEvidence(r,s,s,{c:p,t:at/1000});return r;}
const raw={AAPL:direct('AAPL',100.000001,t-1000),STALE:direct('STALE',20,t-180000),FUTUR:direct('FUTUR',30,t+60000),'2222.SR':{price:9,change:0,changePercent:0},CONFL:direct('CONFL',1,t),confl:direct('CONFL',2,t)};
const session=verifiedUsMarketObservation({exchange:'US',isOpen:true,holiday:null,session:'regular'},t);
publishMarketQuoteQuality('owner',['AAPL','STALE','FUTUR','2222.SR','CONFL'],raw,session,t);
function App(){const [mode,setMode]=useState('owner'),{maskSensitive,setMaskSensitive}=usePrivacyMask();const auth={isAdmin:mode!=='member',user:{id:mode}} as any;return <AuthContext.Provider value={auth}><button onClick={()=>setMode('member')}>Switch member</button><button onClick={()=>setMode('other')}>Switch other owner</button><button onClick={()=>setMode('owner')}>Switch owner</button><button onClick={()=>setMaskSensitive(!maskSensitive)}>Privacy</button><button onClick={()=>publishMarketQuoteQuality('owner',['AAPL'],raw,null,t)}>Close session</button><MarketQuoteQualityPanel/></AuthContext.Provider>;}
createRoot(document.getElementById('root')!).render(<PrivacyProvider><App/></PrivacyProvider>);
