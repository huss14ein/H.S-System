import React, { useState } from 'react';
import { createRoot } from 'react-dom/client';
import Rewards from '../../pages/Rewards';
import { AuthContext } from '../../context/AuthContext';
import { DataContext } from '../../context/DataContext';
import { CurrencyProvider } from '../../context/CurrencyContext';
import { ToastProvider } from '../../context/ToastContext';
import { MarketPricesContext } from '../../context/MarketDataContext';
import { normalizeRewardsAccount, normalizeRewardsLot, normalizeRewardsTransaction } from '../../services/rewards/rewardsDomain';
import type { FinancialData } from '../../types';
import type { VerifiedCashbackPostInput } from '../../services/rewards/orchestrator';

const card = '66666666-6666-6666-6666-666666666666';
const walletId = '33333333-3333-3333-3333-333333333333';
function Harness() {
  const [role, setRole] = useState('Admin');
  const [data, setData] = useState<FinancialData>({
    accounts: [{ id: card, name: 'Fixture card', type: 'Credit', currency: 'SAR', balance: -150 }],
    assets: [], liabilities: [], goals: [], transactions: [], investments: [], subscriptions: [], recurringTransactions: [], budgets: [],
    rewardsAccounts: [{ id: walletId, currentBalance: 11.30, providerName: 'Synthetic cashback', rewardType: 'cash', unitLabel: 'SAR', fiatCurrency: 'SAR', pointsPerFiatUnit: 1, linkedAccountId: card, templateKey: 'card_cashback' }],
    rewardsTransactions: [], rewardsLots: [], rewardsTxLinks: [], settings: { monthStartDay: 1, includeRewardsInNetWorth: true },
  } as unknown as FinancialData);
  const postVerifiedCashbackNotice = async (input: VerifiedCashbackPostInput) => {
    const response = await fetch('/cashback-fixture-rpc', { method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ ...input, expectedDestinationBalance: data.accounts.find(a => a.id === input.destinationAccountId)?.balance ?? null }) });
    const r = await response.json();
    if (!r.ok) return r;
    setData(d => ({ ...d, rewardsAccounts: [normalizeRewardsAccount(r.wallet_data)],
      rewardsTransactions: [normalizeRewardsTransaction(r.reward_data), ...(d.rewardsTransactions ?? []).filter(x => x.id !== r.reward_id)],
      rewardsLots: (r.lots_data ?? []).map(normalizeRewardsLot),
      accounts: d.accounts.map(a => a.id === r.destination_data?.id ? { ...a, balance: Number(r.destination_data.balance) } : a) }));
    return { ok: true, alreadyPosted: r.already_posted };
  };
  return <AuthContext.Provider value={{ userRole: role, user: { id: '11111111-1111-1111-1111-111111111111' } } as any}>
    <DataContext.Provider value={{ data, getRewardsOrchestratorDeps: () => ({ postVerifiedCashbackNotice }) } as any}>
      <CurrencyProvider><MarketPricesContext.Provider value={{ simulatedPrices: {} } as any}><ToastProvider>
        <button onClick={() => setRole('Restricted')}>Switch fixture to restricted</button>
        <p>Fixture card: {data.accounts[0].balance.toFixed(2)}</p>
        <Rewards />
      </ToastProvider></MarketPricesContext.Provider></CurrencyProvider>
    </DataContext.Provider>
  </AuthContext.Provider>;
}
createRoot(document.getElementById('root')!).render(<Harness/>);
