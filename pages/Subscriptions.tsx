import SubscriptionRenewalCalendar from '../components/SubscriptionRenewalCalendar';
import {usePrivacyMask} from '../context/PrivacyContext';
import {parseSubscriptionMinor,renewalDateValid,nativeSubscriptionAmount} from '../services/subscriptionRenewals';
import {useConfirmAction} from '../hooks/useConfirmAction';
import React, { useMemo, useRef, useState } from 'react';
import { useData } from '../context/DataContext';
import { useAuth } from '../context/AuthContext';
import { useToast } from '../context/ToastContext';
import { supabase } from '../services/supabaseClient';
import { isRestrictedRole } from '../utils/role';
import type { Page, SubscriptionRecord } from '../types';
import { useCanonicalSpotFx } from '../hooks/useCanonicalFinancialMetrics';
import { insertSubscription, monthlySubscriptionAmountSar, updateSubscriptionStatus } from '../services/subscriptionLifecycle';

function newId(): string {
  try {
    return crypto.randomUUID();
  } catch {
    // subscriptions.id is UUID, not a free-form text identifier.
    throw new Error('Could not generate a subscription identifier');
  }
}

const CADENCES: SubscriptionRecord['cadence'][] = ['monthly', 'yearly', 'weekly'];

const Subscriptions: React.FC<{ setActivePage?: (page: Page) => void }> = () => {
  const { data, applyFinancialDataPatch } = useData();
  const auth = useAuth();
  const { showToast: toast } = useToast();
  const sarPerUsd = useCanonicalSpotFx();
  const {maskSensitive}=usePrivacyMask();
  const confirmAction=useConfirmAction();
  const subscriptionsKnown = Array.isArray(data?.subscriptions);
  const canMutate = !!auth?.user?.id && subscriptionsKnown && !isRestrictedRole(auth?.userRole) && !maskSensitive;
  const subs = data?.subscriptions ?? [];

  const [name, setName] = useState('');
  const [amount, setAmount] = useState('');
  const [cadence, setCadence] = useState<SubscriptionRecord['cadence']>('monthly');
  const [nextRenewalDate, setNextRenewalDate] = useState('');
  const [inputCurrency, setInputCurrency] = useState<'SAR' | 'USD'>('SAR');
  const [busy, setBusy] = useState(false);
  const busyRef = useRef(false);

  const monthlyTotal = useMemo(
    () => subs.filter((s) => s.status === 'active').reduce((sum, s) => sum + monthlySubscriptionAmountSar(s, sarPerUsd), 0),
    [subs, sarPerUsd],
  );

  const addSub = async () => {
    if (!canMutate || busyRef.current) return;
    if (!name.trim()) return toast('Name is required', 'error');
    const exact=parseSubscriptionMinor(amount);
    if (exact===null) return toast('Enter a positive amount with at most two decimal places', 'error');
    if(nextRenewalDate&&!renewalDateValid(nextRenewalDate))return toast('Enter a valid renewal date','error');
    const amt=Number(exact)/100;
    busyRef.current = true;
    setBusy(true);
    try {
      const sub: SubscriptionRecord = {
        id: newId(),
        name: name.trim(),
        amount: amt,
        currency: inputCurrency,
        cadence,
        nextRenewalDate: nextRenewalDate || undefined,
        status: 'active',
      };
      await insertSubscription(supabase, auth?.user?.id, sub);
      applyFinancialDataPatch((prev) => ({ ...prev, subscriptions: [sub, ...(prev.subscriptions ?? []).filter((s) => s.id !== sub.id)] }));
      setName('');
      setAmount('');
      setNextRenewalDate('');
      toast('Subscription added', 'success');
    } catch (error) {
      toast(`Could not save: ${error instanceof Error ? error.message : String(error)}`, 'error');
    } finally {
      busyRef.current = false;
      setBusy(false);
    }
  };

  const setStatus = async (sub: SubscriptionRecord, status: SubscriptionRecord['status']) => {
    if (!canMutate || busyRef.current) return;
    busyRef.current = true;
    setBusy(true);
    try {
      if(status==='cancelled'&&!(await confirmAction({title:'Mark subscription cancelled in Finova?',message:'Confirm cancellation with the provider separately. This updates only the saved Finova status and does not cancel a service or refund a payment.',nonFinancial:true,confirmLabel:'Mark cancelled'})))return;
      await updateSubscriptionStatus(supabase, auth?.user?.id, sub.id, status);
      applyFinancialDataPatch((prev) => ({
        ...prev,
        subscriptions: (prev.subscriptions ?? []).map((s) => (s.id === sub.id ? { ...s, status } : s)),
      }));
      toast('Subscription status updated', 'success');
    } catch (error) {
      toast(`Could not update: ${error instanceof Error ? error.message : String(error)}`, 'error');
    } finally {
      busyRef.current = false;
      setBusy(false);
    }
  };

  if(!auth?.user?.id||maskSensitive)return <div className="p-4"><h1>Subscriptions</h1><p role="status">Private subscription details are unavailable while privacy is masked or account scope is unavailable.</p></div>;
  return (
    <div className="space-y-6 p-4 md:p-6">
      <div className="flex flex-wrap items-baseline justify-between gap-2">
        <div>
          <h1 className="text-2xl font-semibold text-dark">Subscriptions</h1>
          <p className="text-sm text-slate-500 mt-1">Recurring services — planned amounts and renewal dates only. This does not record payment or cancel the provider’s service.</p>
        </div>
        <div className="text-sm text-slate-500">
          Monthly planning equivalent (not actual spend) <span className="font-semibold text-dark">{subscriptionsKnown&&subs.every(s=>s.currency==='SAR'&&parseSubscriptionMinor(String(s.amount))!==null) ? `≈ ${monthlyTotal.toFixed(2)} SAR` : 'N/A — use native renewal amounts'}</span>
        </div>
      </div>

      <SubscriptionRenewalCalendar rows={data?.subscriptions}/>
      {canMutate && (
        <div className="rounded-xl border border-slate-200 bg-white p-4 grid gap-3 md:grid-cols-4">
          <input className="border rounded px-2 py-1.5 text-sm md:col-span-2" placeholder="Service name" value={name} onChange={(e) => setName(e.target.value)} />
          <input type="number" min="0" step="0.01" className="border rounded px-2 py-1.5 text-sm" placeholder="Amount" value={amount} onChange={(e) => setAmount(e.target.value)} />
          <select aria-label="Subscription currency" className="border rounded px-2 py-1.5 text-sm" value={inputCurrency} onChange={(e) => setInputCurrency(e.target.value as 'SAR' | 'USD')}>
            <option value="SAR">SAR</option>
            <option value="USD">USD</option>
          </select>
          <select className="border rounded px-2 py-1.5 text-sm" value={cadence} onChange={(e) => setCadence(e.target.value as SubscriptionRecord['cadence'])}>
            {CADENCES.map((c) => <option key={c} value={c}>{c}</option>)}
          </select>
          <label className="text-xs text-slate-500 md:col-span-2">
            Next renewal (optional)
            <input type="date" className="block w-full border rounded px-2 py-1.5 text-sm" value={nextRenewalDate} onChange={(e) => setNextRenewalDate(e.target.value)} />
          </label>
          <button type="button" disabled={busy} className="btn-primary md:col-span-4 disabled:opacity-50" onClick={addSub}>Add subscription</button>
        </div>
      )}

      <div className="rounded-xl border border-slate-200 bg-white overflow-x-auto">
        <table className="min-w-full text-sm">
          <thead className="bg-slate-50 text-left text-slate-500">
            <tr>
              <th className="p-2">Service</th>
              <th className="p-2">Amount</th>
              <th className="p-2">Cadence</th>
              <th className="p-2">Monthly eq.</th>
              <th className="p-2">Next renewal</th>
              <th className="p-2">Status</th>
              <th className="p-2"></th>
            </tr>
          </thead>
          <tbody>
            {subs.map((s) => (
              <tr key={s.id} className="border-t">
                <td className="p-2 font-medium">{s.name}</td>
                <td className="p-2">{(s.currency==='SAR'||s.currency==='USD')&&parseSubscriptionMinor(String(s.amount))!==null?nativeSubscriptionAmount(parseSubscriptionMinor(String(s.amount))!,s.currency):'N/A'}</td>
                <td className="p-2 text-slate-500">{s.cadence}</td>
                <td className="p-2">{s.currency==='SAR'&&parseSubscriptionMinor(String(s.amount))!==null?`≈ ${monthlySubscriptionAmountSar(s,sarPerUsd).toFixed(2)} SAR`:'N/A'}</td>
                <td className="p-2">{s.nextRenewalDate ?? 'Not set'}</td>
                <td className="p-2">
                  <span className={`text-xs px-2 py-0.5 rounded-full ${s.status === 'active' ? 'bg-green-100 text-green-700' : s.status === 'paused' ? 'bg-amber-100 text-amber-700' : 'bg-slate-100 text-slate-600'}`}>{s.status}</span>
                </td>
                <td className="p-2 text-right space-x-2">
                  {canMutate && s.status !== 'active' && (
                    <button type="button" disabled={busy} className="text-xs text-secondary" onClick={() => setStatus(s, 'active')}>Activate</button>
                  )}
                  {canMutate && s.status === 'active' && (
                    <button type="button" disabled={busy} className="text-xs text-amber-700" onClick={() => setStatus(s, 'paused')}>Pause</button>
                  )}
                  {canMutate && s.status !== 'cancelled' && (
                    <button type="button" disabled={busy} className="text-xs text-red-600" onClick={() => setStatus(s, 'cancelled')}>Mark cancelled</button>
                  )}
                </td>
              </tr>
            ))}
            {subs.length === 0 && (
              <tr><td className="p-3 text-slate-500" colSpan={7}>{subscriptionsKnown ? 'No subscriptions yet.' : 'Subscription records are loading or unavailable.'}</td></tr>
            )}
          </tbody>
        </table>
      </div>
    </div>
  );
};

export default Subscriptions;
