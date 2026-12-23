import { useState } from 'react';
import { createRoot } from 'react-dom/client';
import VerifiedCashbackNoticeModal from '../../components/rewards/VerifiedCashbackNoticeModal';
import type { Account, RewardsAccount } from '../../types';
const card = '66666666-6666-6666-6666-666666666666';
const walletId = '33333333-3333-3333-3333-333333333333';
function Fixture() {
  const [wallet, setWallet] = useState<RewardsAccount>({ id: walletId, currentBalance: 0, providerName: 'Synthetic cashback', rewardType:'cash', unitLabel:'SAR', fiatCurrency:'SAR', pointsPerFiatUnit:1, linkedAccountId:card, templateKey:'card_cashback' });
  const [accounts, setAccounts] = useState<Account[]>([{ id:card,name:'Fixture card',type:'Credit',currency:'SAR',balance:-200 }]);
  const [dialog, setDialog] = useState<'earn'|'redeem'|null>(null);
  const [message, setMessage] = useState('');
  return <main>
    <p>Wallet: {wallet.currentBalance.toFixed(2)}</p><p>Card: {accounts[0].balance.toFixed(2)}</p>
    <button onClick={() => setDialog('earn')}>Record wallet credit</button>
    <button onClick={() => setDialog('redeem')}>Record posted redemption</button>
    <p role="status">{message}</p>
    {dialog && <VerifiedCashbackNoticeModal wallet={wallet} accounts={accounts} initialKind={dialog}
      onClose={() => setDialog(null)}
      onPost={async input => {
        const response = await fetch('/cashback-fixture-rpc',{method:'POST',headers:{'Content-Type':'application/json'},
          body:JSON.stringify({...input,expectedDestinationBalance:accounts.find(a=>a.id===input.destinationAccountId)?.balance??null})});
        const r = await response.json();
        if (!r.ok) return r;
        setWallet(w=>({...w,currentBalance:Number(r.wallet_balance)}));
        if(r.destination_data) setAccounts(a=>a.map(x=>x.id===r.destination_data.id?{...x,balance:Number(r.destination_data.balance)}:x));
        setMessage(r.already_posted?'Already posted':'Posted');
        return {ok:true,alreadyPosted:r.already_posted};
      }}
      onLink={async()=>({ok:false,error:'Fixture does not change link'})}
    />}
  </main>;
}
createRoot(document.getElementById('root')!).render(<Fixture/>);
