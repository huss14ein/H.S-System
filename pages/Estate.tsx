import React, { useMemo, useState, useRef } from 'react';
import { useData } from '../context/DataContext';
import { useAuth } from '../context/AuthContext';
import { useToast } from '../context/ToastContext';
import { supabase } from '../services/supabaseClient';
import { usePrivacyMask } from '../context/PrivacyContext';
import {deleteEstateReference,parseEstateShare,parsePensionBalance,recordedEstateAllocation,saveEstateBeneficiary,savePensionReference} from '../services/estatePlanning';
import {useConfirmAction} from '../hooks/useConfirmAction';
import type { EstateBeneficiary, Page, PensionAccount } from '../types';

const PENSION_KINDS: PensionAccount['kind'][] = ['gosi', 'provident', 'pension', 'other'];

const Estate: React.FC<{ setActivePage?: (page: Page) => void }> = () => {
  const { data, applyFinancialDataPatch } = useData();
  const auth = useAuth();
  const { showToast: toast } = useToast();
  const {maskSensitive}=usePrivacyMask();
  const confirmAction=useConfirmAction();
  const canMutate = !!auth?.isAdmin&&!!auth.user?.id&&!maskSensitive&&Array.isArray(data?.estateBeneficiaries)&&Array.isArray(data?.pensionAccounts);
  const beneficiaries = data?.estateBeneficiaries ?? [];
  const pensions = data?.pensionAccounts ?? [];

  const [name, setName] = useState('');
  const [relationship, setRelationship] = useState('');
  const [share, setShare] = useState('');
  const [pName, setPName] = useState('');
  const [pKind, setPKind] = useState<PensionAccount['kind']>('gosi');
  const [pBalance, setPBalance] = useState('');
  const [busy, setBusy] = useState(false);

  const busyRef=useRef(false);
  const allocation=useMemo(()=>recordedEstateAllocation(beneficiaries),[beneficiaries]);
  const run=async(action:()=>Promise<void>)=>{
    if(!canMutate||busyRef.current)return;
    busyRef.current=true;setBusy(true);
    try{await action();}catch(error){toast(error instanceof Error?error.message:String(error),'error');}finally{busyRef.current=false;setBusy(false);}
  };
  const addBeneficiary=()=>run(async()=>{
    if(!name.trim())throw Error('Name is required.');
    const parsed=parseEstateShare(share);
    if(parsed!=null&&Math.round((allocation.percent+parsed)*100)>10000)throw Error('Recorded allocation would exceed 100%; review existing entries first.');
    const row:EstateBeneficiary={id:crypto.randomUUID(),name:name.trim(),relationship:relationship.trim()||undefined,sharePercent:parsed};
    await saveEstateBeneficiary(supabase,auth?.user?.id,row);
    applyFinancialDataPatch(prev=>({...prev,estateBeneficiaries:[row,...(prev.estateBeneficiaries??[]).filter(x=>x.id!==row.id)]}));
    setName('');setRelationship('');setShare('');toast('Beneficiary reference saved','success');
  });
  const addPension=()=>run(async()=>{
    if(!pName.trim())throw Error('Name is required.');
    const row:PensionAccount={id:crypto.randomUUID(),name:pName.trim(),kind:pKind,balance:parsePensionBalance(pBalance),currency:'SAR'};
    await savePensionReference(supabase,auth?.user?.id,row);
    applyFinancialDataPatch(prev=>({...prev,pensionAccounts:[row,...(prev.pensionAccounts??[]).filter(x=>x.id!==row.id)]}));
    setPName('');setPBalance('');toast('Pension reference saved','success');
  });
  const remove=(table:'estate_beneficiaries'|'pension_accounts',id:string)=>run(async()=>{
    if(!(await confirmAction({title:'Remove recorded reference?',message:'This removes only the selected Finova reference. It does not modify any provider, payment, or legal designation.',nonFinancial:true,variant:'danger',confirmLabel:'Remove reference'})))return;
    await deleteEstateReference(supabase,auth?.user?.id,table,id);
    if(table==='estate_beneficiaries')applyFinancialDataPatch(prev=>({...prev,estateBeneficiaries:(prev.estateBeneficiaries??[]).filter(x=>x.id!==id)}));
    else applyFinancialDataPatch(prev=>({...prev,pensionAccounts:(prev.pensionAccounts??[]).filter(x=>x.id!==id)}));
    toast('Reference removed','success');
  });
  if(!auth?.isAdmin||maskSensitive)return <div className="p-4"><h1>Estate &amp; Pension</h1><p role="status">Private planning references are available only to the approved owner with privacy unmasked.</p></div>;

  return (
    <div className="space-y-8 p-4 md:p-6">
      <div>
        <h1 className="text-2xl font-semibold text-dark">Estate &amp; Pension</h1>
        <p className="text-sm text-slate-500 mt-1">
          Private recorded planning references, not verified provider valuations, legal beneficiary designations or inheritance calculations. No payment or provider change.
        </p>
      </div>

      <section className="space-y-3">
        <div className="flex flex-wrap items-baseline justify-between gap-2">
          <h2 className="text-lg font-semibold text-dark">Beneficiaries</h2>
          <div className="text-sm text-slate-500">
            Recorded shares <span className={`font-semibold ${allocation.remaining===null?'text-red-600':'text-dark'}`}>{Array.isArray(data?.estateBeneficiaries)?allocation.percent+'%':'N/A'}</span>
          </div>
        </div>
        <p className="text-sm text-slate-600">{allocation.unknown>0?`${allocation.unknown} share(s) unspecified; no inferred allocation.`:allocation.remaining===null?'Recorded shares exceed 100%; review the entries.':'Recorded shares do not determine legal entitlements.'}</p>
        {canMutate && (
          <div className="rounded-xl border border-slate-200 bg-white p-4 grid gap-3 md:grid-cols-4">
            <input className="border rounded px-2 py-1.5 text-sm" placeholder="Name" value={name} onChange={(e) => setName(e.target.value)} />
            <input className="border rounded px-2 py-1.5 text-sm" placeholder="Relationship" value={relationship} onChange={(e) => setRelationship(e.target.value)} />
            <input type="number" min="0" max="100" className="border rounded px-2 py-1.5 text-sm" placeholder="Share %" value={share} onChange={(e) => setShare(e.target.value)} />
            <button type="button" disabled={busy} className="btn-primary disabled:opacity-50" onClick={addBeneficiary}>Add</button>
          </div>
        )}
        <div className="rounded-xl border border-slate-200 bg-white overflow-x-auto">
          <table className="min-w-full text-sm">
            <thead className="bg-slate-50 text-left text-slate-500">
              <tr><th className="p-2">Name</th><th className="p-2">Relationship</th><th className="p-2">Share</th><th className="p-2"></th></tr>
            </thead>
            <tbody>
              {beneficiaries.map((b) => (
                <tr key={b.id} className="border-t">
                  <td className="p-2 font-medium">{b.name}</td>
                  <td className="p-2 text-slate-500">{b.relationship ?? '—'}</td>
                  <td className="p-2">{b.sharePercent != null ? `${b.sharePercent}%` : '—'}</td>
                  <td className="p-2 text-right">{canMutate && <button type="button" className="text-xs text-red-600" disabled={busy} onClick={() => remove('estate_beneficiaries',b.id)}>Delete</button>}</td>
                </tr>
              ))}
              {beneficiaries.length === 0 && <tr><td className="p-3 text-slate-500" colSpan={4}>{Array.isArray(data?.estateBeneficiaries)?'No recorded beneficiaries.':'Source read unavailable.'}</td></tr>}
            </tbody>
          </table>
        </div>
      </section>

      <section className="space-y-3">
        <div className="flex flex-wrap items-baseline justify-between gap-2">
          <h2 className="text-lg font-semibold text-dark">Pension &amp; GOSI</h2>
          <div className="text-sm text-slate-500">
            Combined verified value: N/A
          </div>
        </div>
        {canMutate && (
          <div className="rounded-xl border border-slate-200 bg-white p-4 grid gap-3 md:grid-cols-4">
            <input className="border rounded px-2 py-1.5 text-sm" placeholder="Account name" value={pName} onChange={(e) => setPName(e.target.value)} />
            <select className="border rounded px-2 py-1.5 text-sm" value={pKind} onChange={(e) => setPKind(e.target.value as PensionAccount['kind'])}>
              {PENSION_KINDS.map((k) => <option key={k} value={k}>{k}</option>)}
            </select>
            <input type="number" min="0" className="border rounded px-2 py-1.5 text-sm" placeholder="Balance (SAR)" value={pBalance} onChange={(e) => setPBalance(e.target.value)} />
            <button type="button" disabled={busy} className="btn-primary disabled:opacity-50" onClick={addPension}>Add</button>
          </div>
        )}
        <div className="rounded-xl border border-slate-200 bg-white overflow-x-auto">
          <table className="min-w-full text-sm">
            <thead className="bg-slate-50 text-left text-slate-500">
              <tr><th className="p-2">Account</th><th className="p-2">Kind</th><th className="p-2">Balance</th><th className="p-2"></th></tr>
            </thead>
            <tbody>
              {pensions.map((p) => (
                <tr key={p.id} className="border-t">
                  <td className="p-2 font-medium">{p.name}</td>
                  <td className="p-2 text-slate-500 uppercase">{p.kind}</td>
                  <td className="p-2">{Number.isFinite(Number(p.balance))?Number(p.balance).toFixed(2):'N/A'} {p.currency} · recorded reference</td>
                  <td className="p-2 text-right">{canMutate && <button type="button" className="text-xs text-red-600" disabled={busy} onClick={() => remove('pension_accounts',p.id)}>Delete</button>}</td>
                </tr>
              ))}
              {pensions.length === 0 && <tr><td className="p-3 text-slate-500" colSpan={4}>{Array.isArray(data?.pensionAccounts)?'No recorded pension references.':'Source read unavailable.'}</td></tr>}
            </tbody>
          </table>
        </div>
      </section>
    </div>
  );
};

export default Estate;
