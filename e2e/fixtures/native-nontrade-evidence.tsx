import {useState} from 'react';
import {createRoot} from 'react-dom/client';
import ExactHistoricalSettlementPanel from '../../components/reconciliation/ExactHistoricalSettlementPanel';
import VerifiedNativeNontradePanel from '../../components/VerifiedNativeNontradePanel';
import {AuthContext} from '../../context/AuthContext';
import {DataContext} from '../../context/DataContext';
import {ConfirmActionProvider} from '../../hooks/useConfirmAction';
import {PrivacyProvider,usePrivacyMask} from '../../context/PrivacyContext';
function Mask(){const p=usePrivacyMask();return <button onClick={()=>p.setMaskSensitive(!p.maskSensitive)}>Toggle privacy</button>;}
function Harness(){
 const [role,setRole]=useState('Admin');
 const uid='11111111-1111-4111-8111-111111111111',account='33333333-3333-4333-8333-333333333333',portfolio='44444444-4444-4444-8444-444444444444';
 const fixtureId=(i:number)=>'80000000-0000-4000-8000-'+String(i).padStart(12,'0');
 const base=(i:number,type:string='dividend',total:number=10,currency:string='SAR',quantity:number=0,price:number=0)=>({id:fixtureId(i),accountId:account,portfolioId:portfolio,date:'2025-01-01',symbol:type==='deposit'?'CASH':'SYN',type,total,currency,quantity,price});
 const transactionRows=[...Array.from({length:28},(_,i)=>base(i+1,'dividend',10,(i+1)%2===0?'USD':'SAR')),base(29,'dividend',1,'USD'),base(30,'dividend',2,'USD'),base(31,'buy',100,'SAR',2,50),base(32,'buy',20,'SAR',1,20),base(33,'sell',180,'SAR',3,60),base(34,'deposit',1000)];
 const data={investmentTransactions:transactionRows,accounts:[{id:account,user_id:uid,name:'Synthetic SAR broker',type:'Investment',currency:'SAR',balance:500.25},{id:'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',name:'Unrelated account',type:'Investment',currency:'SAR',owner:'Other person',balance:100}],investments:[{id:portfolio,user_id:uid,accountId:account,name:'Synthetic portfolio',currency:'USD',holdings:[]}]};
 return <AuthContext.Provider value={{userRole:role,user:{id:uid}} as any}><DataContext.Provider value={{data} as any}><PrivacyProvider><ConfirmActionProvider><Mask/><button onClick={()=>setRole('Restricted')}>Switch role</button><VerifiedNativeNontradePanel/><ExactHistoricalSettlementPanel/></ConfirmActionProvider></PrivacyProvider></DataContext.Provider></AuthContext.Provider>;
}
createRoot(document.getElementById('root')!).render(<Harness/>);
