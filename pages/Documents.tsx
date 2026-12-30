import React, {useMemo,useRef,useState} from 'react';
import { useData } from '../context/DataContext';
import { useAuth } from '../context/AuthContext';
import { useToast } from '../context/ToastContext';
import { supabase } from '../services/supabaseClient';
import {usePrivacyMask} from '../context/PrivacyContext';
import {useConfirmAction} from '../hooks/useConfirmAction';
import {filterVaultReferences,removeVaultReference,saveVaultReference} from '../services/documentVaultReferences';
import type { Page, VaultDocument } from '../types';

const KINDS: VaultDocument['kind'][] = ['deed', 'contract', 'statement', 'other'];

const Documents: React.FC<{ setActivePage?: (page: Page) => void }> = ({setActivePage}) => {
  const { data, applyFinancialDataPatch } = useData();
  const auth = useAuth();
  const { showToast: toast } = useToast();
  const {maskSensitive}=usePrivacyMask();const confirmAction=useConfirmAction();
  const canMutate=!!auth?.isAdmin&&!!auth.user?.id&&!maskSensitive&&Array.isArray(data?.vaultDocuments);
  const docs = data?.vaultDocuments ?? [];

  const [title, setTitle] = useState('');
  const [kind, setKind] = useState<VaultDocument['kind']>('other');
  const [notes, setNotes] = useState('');
  const [busy, setBusy] = useState(false);

  const [query,setQuery]=useState(''),[filter,setFilter]=useState<VaultDocument['kind']|'all'>('all');
  const shown=useMemo(()=>filterVaultReferences(docs,query,filter),[docs,query,filter]);
  const busyRef=useRef(false);
  const run=async(action:()=>Promise<void>)=>{
    if(!canMutate||busyRef.current)return;busyRef.current=true;setBusy(true);
    try{await action();}catch(error){toast(error instanceof Error?error.message:String(error),'error');}finally{busyRef.current=false;setBusy(false);}
  };
  const addDoc=()=>run(async()=>{
    if(!title.trim())throw Error('Title required.');
    const doc:VaultDocument={id:crypto.randomUUID(),title:title.trim(),kind,notes:notes.trim()||undefined,createdAt:new Date().toISOString()};
    await saveVaultReference(supabase,auth?.user?.id,doc);
    applyFinancialDataPatch(prev=>({...prev,vaultDocuments:[doc,...(prev.vaultDocuments??[]).filter(x=>x.id!==doc.id)]}));
    setTitle('');setNotes('');toast('Document reference saved','success');
  });
  const deleteDoc=(id:string)=>run(async()=>{
    if(!(await confirmAction({title:'Remove vault reference?',message:'Only this metadata reference will be removed. This does not delete any original file, backup, statement or financial record.',nonFinancial:true,variant:'danger',confirmLabel:'Remove reference'})))return;
    await removeVaultReference(supabase,auth?.user?.id,id);
    applyFinancialDataPatch(prev=>({...prev,vaultDocuments:(prev.vaultDocuments??[]).filter(x=>x.id!==id)}));toast('Reference removed','success');
  });
  if(!auth?.isAdmin||maskSensitive)return <div className="p-4"><h1>Document Vault</h1><p role="status">Private document references require the approved owner and unmasked privacy.</p></div>;

  return (
    <div className="space-y-6 p-4 md:p-6">
      <div>
        <h1 className="text-2xl font-semibold text-dark">Document Vault</h1>
        <p className="text-sm text-slate-500 mt-1">
          Private reference index for deeds, contracts and statements. A listed reference is not an uploaded or backed-up file; originals remain in their authorized secure storage.
        </p>
      </div>

      {setActivePage&&<button type="button" className="btn-outline" onClick={()=>setActivePage('Statement History')}>Open verified statement history</button>}
      <div className="flex flex-wrap gap-2"><label className="text-sm">Search references<input className="input-base w-full" value={query} onChange={e=>setQuery(e.target.value)}/></label><label className="text-sm">Document kind<select className="input-base w-full" value={filter} onChange={e=>setFilter(e.target.value as typeof filter)}><option value="all">All</option>{KINDS.map(k=><option key={k}>{k}</option>)}</select></label></div>
      {canMutate && (
        <div className="rounded-xl border border-slate-200 bg-white p-4 grid gap-3 md:grid-cols-4">
          <input className="border rounded px-2 py-1.5 text-sm md:col-span-2" placeholder="Title" value={title} onChange={(e) => setTitle(e.target.value)} />
          <select className="border rounded px-2 py-1.5 text-sm" value={kind} onChange={(e) => setKind(e.target.value as VaultDocument['kind'])}>
            {KINDS.map((k) => <option key={k} value={k}>{k}</option>)}
          </select>
          <button type="button" disabled={busy} className="btn-primary disabled:opacity-50" onClick={addDoc}>Add</button>
          <input className="border rounded px-2 py-1.5 text-sm md:col-span-4" placeholder="Notes (optional)" value={notes} onChange={(e) => setNotes(e.target.value)} />
        </div>
      )}

      <div className="rounded-xl border border-slate-200 bg-white overflow-x-auto">
        <table className="min-w-full text-sm">
          <thead className="bg-slate-50 text-left text-slate-500">
            <tr>
              <th className="p-2">Title</th>
              <th className="p-2">Kind</th>
              <th className="p-2">Notes</th>
              <th className="p-2"></th>
            </tr>
          </thead>
          <tbody>
            {shown.map((d) => (
              <tr key={d.id} className="border-t">
                <td className="p-2 font-medium">{d.title}</td>
                <td className="p-2 text-slate-500">{d.kind}</td>
                <td className="p-2 text-slate-500">{d.notes ?? '—'}</td>
                <td className="p-2 text-right">
                  {canMutate && (
                    <button type="button" className="text-xs text-red-600" disabled={busy} onClick={() => deleteDoc(d.id)}>Remove reference</button>
                  )}
                </td>
              </tr>
            ))}
            {shown.length === 0 && (
              <tr><td className="p-3 text-slate-500" colSpan={4}>{!Array.isArray(data?.vaultDocuments)?'Reference source unavailable.':docs.length?'No matching references.':'No recorded references.'}</td></tr>
            )}
          </tbody>
        </table>
      </div>
    </div>
  );
};

export default Documents;
