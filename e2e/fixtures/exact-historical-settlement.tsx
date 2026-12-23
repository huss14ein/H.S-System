import {createRoot} from 'react-dom/client';
import {useState} from 'react';
import ExactHistoricalSettlementPanel from '../../components/reconciliation/ExactHistoricalSettlementPanel';
import {DataContext} from '../../context/DataContext';
import {AuthContext} from '../../context/AuthContext';
import {PrivacyProvider} from '../../context/PrivacyContext';
import type {FinancialData} from '../../types';
const account='e4444444-4444-4444-4444-444444444444',portfolio='e8888888-8888-8888-8888-888888888888',id=(v:number)=>'10000000-0000-0000-0000-'+String(v).padStart(12,'0');
const base=[['a2222222-2222-2222-2222-222222222222','AUDIT','buy',102.47],['a4444444-4444-4444-4444-444444444444','AUDIT','sell',40],[id(11),'ALIGNED','buy',1],[id(12),'ALIGNED','buy',4],[id(13),'ALIGNED','sell',3],[id(21),'PENDING','buy',102.46],[id(22),'PENDING','sell',40],[id(41),'SETTLE','buy',2],[id(42),'SETTLE','sell',3]];
function Harness(){const[enabled,setEnabled]=useState(true);const data={accounts:[{id:account,name:'Synthetic Broker',type:'Investment',currency:'SAR',balance:196.17}],investments:[{id:portfolio,accountId:account,name:'Synthetic Portfolio',currency:'USD',holdings:[]}],investmentTransactions:[...base.map(([id,symbol,type,total])=>({id,symbol,type,total,accountId:account,portfolioId:portfolio,date:'2025-03-10',currency:'USD'})),{id:'basis',accountId:account,portfolioId:portfolio,type:'deposit',total:1,note:'reconciliation:historical_trade_basis:',date:'2025-03-10',currency:'SAR'}]} as unknown as FinancialData;
return <AuthContext.Provider value={{userRole:'Admin',user:enabled?{id:'11111111-1111-1111-1111-111111111111'}:null} as any}><DataContext.Provider value={{data} as any}><PrivacyProvider><button onClick={()=>setEnabled(false)}>Sign out fixture</button><ExactHistoricalSettlementPanel/></PrivacyProvider></DataContext.Provider></AuthContext.Provider>}
createRoot(document.getElementById('root')!).render(<Harness/>);
