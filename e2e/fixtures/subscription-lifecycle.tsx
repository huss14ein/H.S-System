import React, { useState } from 'react';
import { createRoot } from 'react-dom/client';
import Subscriptions from '../../pages/Subscriptions';
import { AuthContext } from '../../context/AuthContext';
import { DataContext } from '../../context/DataContext';
import { CurrencyProvider } from '../../context/CurrencyContext';
import { ToastProvider } from '../../context/ToastContext';
import type { FinancialData } from '../../types';

function Harness() {
  const [role, setRole] = useState('Admin');
  const [data, setData] = useState<FinancialData>({
    accounts: [], assets: [], liabilities: [], goals: [], transactions: [], investments: [], subscriptions: [],
    recurringTransactions: [], budgets: [], settings: { monthStartDay: 1 },
  } as unknown as FinancialData);
  return <AuthContext.Provider value={{ userRole: role, user: { id: '11111111-1111-4111-8111-111111111111' } } as any}>
    <DataContext.Provider value={{ data, applyFinancialDataPatch: setData } as any}>
      <CurrencyProvider><ToastProvider>
        <button onClick={() => setRole('Restricted')}>Switch fixture to restricted</button>
        <Subscriptions />
      </ToastProvider></CurrencyProvider>
    </DataContext.Provider>
  </AuthContext.Provider>;
}
createRoot(document.getElementById('root')!).render(<Harness />);
