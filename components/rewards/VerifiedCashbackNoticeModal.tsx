import { useState } from 'react';
import type { Account, RewardsAccount } from '../../types';
import type { VerifiedCashbackPostInput } from '../../services/rewards/orchestrator';

export default function VerifiedCashbackNoticeModal({ wallet, accounts, initialKind, onClose, onPost, onLink }: {
  wallet: RewardsAccount;
  accounts: Account[];
  initialKind: VerifiedCashbackPostInput['kind'] | 'link';
  onClose: () => void;
  onPost: (input: VerifiedCashbackPostInput) => Promise<{ ok: boolean; alreadyPosted?: boolean; linkedExisting?: boolean; error?: string }>;
  onLink: (walletId: string, cardId: string) => Promise<{ ok: boolean; error?: string }>;
}) {
  const [kind, setKind] = useState<VerifiedCashbackPostInput['kind'] | 'link'>(initialKind);
  const walletDebit = kind === 'expire' || kind === 'clawback';
  const [originalEarnReference, setOriginalEarnReference] = useState('');
  const [sourceReference, setSourceReference] = useState('');
  const [amountSar, setAmountSar] = useState('');
  const [effectiveDate, setDate] = useState('');
  const [expiresOn, setExpiry] = useState('');
  const [destinationKind, setDestinationKind] = useState<'statement_credit' | 'cash_deposit'>('statement_credit');
  const [destinationAccountId, setDestination] = useState(wallet.linkedAccountId ?? '');
  const [confirmed, setConfirmed] = useState(false);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState('');
  const eligible = accounts.filter((a) => a.currency === 'SAR' && (
    kind === 'link' ? a.type === 'Credit' :
      destinationKind === 'statement_credit' ? a.type === 'Credit' && a.id === wallet.linkedAccountId :
        a.type === 'Checking' || a.type === 'Savings'));
  const submit = async () => {
    if (busy || !confirmed) return;
    setMessage('');
    if (kind === 'link') {
      if (!eligible.some((a) => a.id === destinationAccountId)) return setMessage('Select the verified owner SAR credit card.');
    } else if (!/^[A-Za-z0-9_-][A-Za-z0-9_.:-]{0,199}$/.test(sourceReference.trim())
        || !effectiveDate || !/^(?:0|[1-9]\d*)(?:\.\d{1,2})?$/.test(amountSar) || !(Number(amountSar) > 0)
        || (walletDebit && !/^[A-Za-z0-9_-][A-Za-z0-9_.:-]{0,199}$/.test(originalEarnReference.trim()))
        || (kind === 'redeem' && !eligible.some((a) => a.id === destinationAccountId))) {
      return setMessage('Enter the verified bank source reference, original posting date, exact SAR amount and actual destination if applicable.');
    }
    setBusy(true);
    try {
      const result = kind === 'link'
        ? await onLink(wallet.id, destinationAccountId)
        : await onPost({
            walletId: wallet.id, kind, sourceReference, effectiveDate, amountSar,
            originalEarnReference: walletDebit ? originalEarnReference.trim() : undefined,
            expectedWalletBalance: wallet.currentBalance,
            expiresOn: kind === 'earn' ? expiresOn || null : null,
            destinationKind: kind === 'redeem' ? destinationKind : null,
            destinationAccountId: kind === 'redeem' ? destinationAccountId : null,
            confirmed,
          });
      if (!result.ok) { setMessage(result.error ?? 'Not posted. Check the original bank evidence.'); return; }
      onClose();
    } catch (e) {
      setMessage(e instanceof Error ? e.message : 'Posting outcome uncertain; retry only with the same original source reference.');
    } finally { setBusy(false); }
  };
  return (
    <div className="fixed inset-0 z-50 bg-black/40 flex items-center justify-center p-4">
      <section role="dialog" aria-modal="true" aria-label="Verified cashback notice" className="rounded-xl max-w-md w-full bg-white p-5 space-y-3 max-h-[90vh] overflow-auto">
        <h2 className="font-semibold text-lg">{kind === 'link' ? 'Link cashback card' : 'Record verified cashback notice'}</h2>
        <p className="text-sm text-slate-600">{wallet.providerName} · {wallet.currentBalance.toFixed(2)} SAR recorded reward wallet</p>
        {kind !== 'link' && <>
          <p className="text-xs text-slate-600">This records an actual bank posting only. It does not redeem rewards or initiate payment. A wallet credit does not change your bank/card balance or budget. The recorded wallet balance is not a bank-verified total unless its opening and complete history are reconciled.</p>
          <label className="block text-sm">Event
            <select aria-label="Event" className="w-full border rounded p-2" value={kind} onChange={(e) => {
              setKind(e.target.value as VerifiedCashbackPostInput['kind']); setConfirmed(false);
            }}>
              <option value="earn">Earned into wallet</option>
              <option value="redeem">Bank-confirmed posted redemption</option>
              <option value="expire">Verified wallet expiry</option>
              <option value="clawback">Verified unspent earned reward reversal</option>
            </select>
          </label>
          <label className="block text-sm">Stable bank event reference
            <input aria-label="Stable bank event reference" className="w-full border rounded p-2" value={sourceReference} onChange={(e) => setSourceReference(e.target.value)} />
            <span className="text-xs text-slate-500">Use the original event reference or verified privacy-safe fingerprint, not full card details or an invented reference.</span>
          </label>
          {walletDebit && <label className="block text-sm">Original earned-event reference
            <input aria-label="Original earned-event reference" className="w-full border rounded p-2" value={originalEarnReference} onChange={(e) => setOriginalEarnReference(e.target.value)} />
            <span className="text-xs text-slate-500">Only an identified unspent earned lot may be debited. Reversal of a redeemed card or bank credit requires separate financial receipt evidence and cannot be recorded here.</span>
          </label>}
          <label className="block text-sm">Original posting date
            <input aria-label="Original posting date" type="date" className="w-full border rounded p-2" value={effectiveDate} onChange={(e) => setDate(e.target.value)} />
          </label>
          <label className="block text-sm">Exact amount (SAR)
            <input aria-label="Exact amount (SAR)" inputMode="decimal" className="w-full border rounded p-2" value={amountSar} onChange={(e) => setAmountSar(e.target.value)} />
          </label>
          {kind === 'earn' && <label className="block text-sm">Verified expiry date (optional)
            <input aria-label="Verified expiry date" type="date" className="w-full border rounded p-2" value={expiresOn} onChange={(e) => setExpiry(e.target.value)}/>
          </label>}
          {kind === 'redeem' && <label className="block text-sm">Actual posted destination type
            <select aria-label="Actual posted destination type" className="w-full border rounded p-2" value={destinationKind} onChange={(e) => {
              setDestinationKind(e.target.value as 'statement_credit' | 'cash_deposit'); setDestination('');
            }}>
              <option value="statement_credit">Linked credit card statement credit</option>
              <option value="cash_deposit">Verified cash account credit</option>
            </select>
          </label>}
        </>}
        {(kind === 'redeem' || kind === 'link') && <label className="block text-sm">{kind === 'link' ? 'Verified linked credit card' : 'Actual account credited'}
          <select aria-label="Verified destination account" className="w-full border rounded p-2" value={destinationAccountId} onChange={(e) => setDestination(e.target.value)}>
            <option value="">Select account...</option>
            {eligible.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}
          </select>
        </label>}
        {kind !== 'link' && Number(amountSar) > 0 && <p className="rounded bg-slate-50 p-2 text-xs text-slate-700">
          {kind === 'earn' ? 'Wallet increases; no financial account moves.' : walletDebit ? 'Wallet decreases only; bank and card balances stay unchanged.' : 'Wallet decreases; only the verified actual destination receives the credit if not already booked.'}
        </p>}
        <label className="flex gap-2 text-sm items-start"><input type="checkbox" checked={confirmed} onChange={(e) => setConfirmed(e.target.checked)} />
          {kind === 'link' ? 'I verified this wallet belongs to the selected card.' : 'I verified this is an actual posted bank event with the original reference, date, amount, and destination.'}
        </label>
        {message && <p role="alert" className="text-rose-700 text-sm">{message}</p>}
        <div className="flex gap-2 justify-end">
          <button type="button" disabled={busy} onClick={onClose}>Cancel</button>
          <button type="button" className="rounded bg-emerald-700 text-white px-3 py-1.5 disabled:opacity-40" disabled={busy || !confirmed} onClick={submit}>{busy ? 'Verifying…' : 'Record verified event'}</button>
        </div>
      </section>
    </div>
  );
}
