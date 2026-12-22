import React,{useContext,useEffect,useMemo,useState} from 'react';
import {DataContext} from '../context/DataContext';
import {AuthContext} from '../context/AuthContext';
import {supabase} from '../services/supabaseClient';
import {useConfirmAction} from '../hooks/useConfirmAction';
import {eligibleDividendHistoryAnchors,parseStatementDividendRows,type StatementDividendRow} from '../services/reconciliation/historicalDividendRestoration';
import {formatUnknownError} from '../utils/formatUnknownError';
import {getPersonalAccounts,getPersonalInvestments,isPersonalWealth} from '../utils/wealthScope';

type AuditRow={batch_id:string; posted_date:string; symbol:string; currency:string; amount:number; reversed_at:string|null; anchor_date:string};
const HistoricalDividendRestorePanel:React.FC=()=>{
  const ctx=useContext(DataContext);
  const auth=useContext(AuthContext);
  const canRestore=String(auth?.userRole??'').toLowerCase()==='admin';
  const confirm=useConfirmAction();
  const data=ctx?.data;
  const options=useMemo(()=>eligibleDividendHistoryAnchors(
    data ? getPersonalAccounts(data) : [], data ? getPersonalInvestments(data) : [],data?.reconciliationAdjustments??[]),[data]);
  const accounts=useMemo(()=>(data ? getPersonalAccounts(data) : []).filter(a=>a.type==='Investment' && isPersonalWealth(a)),[data]);
  const [portfolioId,setPortfolioId]=useState('');
  const selected=options.find(o=>o.portfolio.id===portfolioId);
  const [raw,setRaw]=useState('');
  const [prepared,setPrepared]=useState<{batch:string;rows:StatementDividendRow[];anchorId:string;accountId:string;portfolioId:string;balance:number}|null>(null);
  const [auditAccount,setAuditAccount]=useState('');
  const [audits,setAudits]=useState<AuditRow[]>([]);
  const [auditError,setAuditError]=useState('');
  const [status,setStatus]=useState('');
  const [busy,setBusy]=useState(false);
  const loadAudit=async(accountId:string)=>{
    if (!supabase || !accountId) return;
    const {data:rows,error}=await supabase.from('historical_dividend_restorations')
      .select('batch_id,posted_date,symbol,currency,amount,reversed_at,anchor_date')
      .eq('account_id',accountId).order('posted_date',{ascending:false}).limit(1000);
    if(error){setAudits([]);setAuditError(formatUnknownError(error));return;}
    setAuditError('');setAudits((rows??[]) as AuditRow[]);
  };
  useEffect(()=>{setAudits([]);setAuditError('');if(auditAccount) void loadAudit(auditAccount);},[auditAccount]);
  const grouped=useMemo(()=>{
    const m=new Map<string,AuditRow[]>();
    for(const r of audits){const list=m.get(r.batch_id)??[];list.push(r);m.set(r.batch_id,list);}
    return [...m.entries()];
  },[audits]);
  const review=()=>{
    try{
      if(!selected) throw new Error('Choose a verified same-day account anchor and portfolio.');
      const rows=parseStatementDividendRows(raw,selected.anchor.effectiveDate.slice(0,10));
      setPrepared({batch:crypto.randomUUID(),rows,anchorId:selected.anchor.id,accountId:selected.account.id,portfolioId:selected.portfolio.id,balance:Number(selected.account.balance)});
      setStatus('');
    }catch(e){setPrepared(null);setStatus(formatUnknownError(e));}
  };
  const apply=async()=>{
    if(!canRestore||!prepared||!supabase||busy) return;
    const plan=prepared;
    const ok=await confirm({title:'Restore verified historical dividends?',message:'Only verified statement rows. Current cash stays unchanged; a labelled non-economic basis correction accompanies each dividend.',
      details:[`${plan.rows.length} historical dividends`,`Current cash remains ${plan.balance}`],confirmLabel:'Restore verified history'});
    if(!ok) return;
    setBusy(true);
    try{
      const {data:result,error}=await supabase.rpc('restore_historical_dividends',{p_account_id:plan.accountId,p_portfolio_id:plan.portfolioId,
        p_anchor_id:plan.anchorId,p_expected_balance:plan.balance,p_batch_id:plan.batch,p_rows:plan.rows});
      if(error) throw error;
      if(!result?.ok || Number(result.cash_delta)!==0) throw new Error('Restoration response did not confirm cash neutrality. Keep the same batch and verify.');
      setStatus(result.already_applied?'Batch already restored; no duplicate rows.':'Historical dividends restored; current cash unchanged.');
      setPrepared(null);setRaw('');setAuditAccount(plan.accountId);
      await ctx?.refreshData();await loadAudit(plan.accountId);
    }catch(e){setStatus(formatUnknownError(e));}
    finally{setBusy(false);}
  };
  const reverse=async(batch:string)=>{
    if(!canRestore||!supabase||!auditAccount||busy) return;
    const accountId=auditAccount;
    const ok=await confirm({title:'Reverse this complete history batch?',message:'Remove the restored dividends and their matching basis corrections together. The original audit stays available and current cash is unchanged.',
      variant:'danger',confirmLabel:'Reverse entire batch'});
    if(!ok) return;
    setBusy(true);
    try{
      const {data:result,error}=await supabase.rpc('reverse_historical_dividend_batch',{p_account_id:accountId,p_batch_id:batch});
      if(error) throw error;
      if(!result?.ok || Number(result.cash_delta)!==0) throw new Error('Reversal was not verified.');
      setStatus('Historical batch reversed; current cash unchanged.');
      await ctx?.refreshData();await loadAudit(accountId);
    }catch(e){setStatus(formatUnknownError(e));}
    finally{setBusy(false);}
  };
  if(!canRestore) return null;
  return <details className="border rounded p-3 mt-3">
    <summary className="text-sm font-medium">Verified historical dividend restoration</summary>
    <p className="text-xs text-slate-600 my-2">Use only dividends individually matched to a trusted broker statement, after current cash was independently reconciled today. Do not upload a statement or personal identifiers. The source hash must be a stable SHA-256 reference for each verified row. This does not reconcile an incomplete cash balance.</p>
    <label className="block text-xs">Portfolio with verified cash anchor</label>
    <select className="input-base w-full" value={portfolioId} disabled={busy} onChange={e=>{setPortfolioId(e.target.value);setPrepared(null);}}>
      <option value="">Choose portfolio</option>
      {options.map(o=><option key={o.portfolio.id} value={o.portfolio.id}>{o.account.name} · {o.portfolio.name} · cash {Number(o.account.balance).toFixed(2)}</option>)}
    </select>
    {!options.length&&<p className="text-xs text-amber-700">No matching same-day cash anchor. Verify the account balance first.</p>}
    <label className="block text-xs mt-3">Verified statement rows (JSON)</label>
    <textarea className="input-base w-full min-h-24" value={raw} disabled={busy}
      placeholder='[{"source_hash":"64-character SHA-256","posted_date":"YYYY-MM-DD","symbol":"TICKER","currency":"USD","amount":0.01}]'
      onChange={e=>{setRaw(e.target.value);setPrepared(null);}}/>
    <button type="button" className="btn-secondary mt-2" disabled={busy||!selected||!raw||!!prepared} onClick={review}>Review rows</button>
    {prepared&&<div className="mt-3 border rounded p-2">
      <p className="text-sm font-semibold">{prepared.rows.length} historical dividends · current cash change 0</p>
      <div className="max-h-48 overflow-auto">
        {prepared.rows.map(r=><p key={r.source_hash} className="text-xs">{r.posted_date} · {r.symbol} · {r.amount} {r.currency}</p>)}
      </div>
      <button type="button" className="btn-primary mt-2" disabled={busy} onClick={()=>void apply()}>{busy?'Working…':'Restore this verified batch'}</button>
    </div>}
    <label className="block text-xs mt-4">Restoration audit / reversal</label>
    <select className="input-base w-full" value={auditAccount} disabled={busy} onChange={e=>setAuditAccount(e.target.value)}>
      <option value="">Choose investment account</option>
      {accounts.map(a=><option key={a.id} value={a.id}>{a.name}</option>)}
    </select>
    {auditError&&<p className="text-xs text-amber-700">{auditError}</p>}
    {grouped.map(([batch,rows])=><div key={batch} className="mt-2 border rounded p-2 text-xs">
      {rows.length} dividends · anchor {rows[0].anchor_date} · {rows.every(r=>r.reversed_at)?'Reversed':'Applied'}
      {rows.every(r=>!r.reversed_at)&&<button className="ml-2 text-rose-700" disabled={busy} type="button" onClick={()=>void reverse(batch)}>Reverse batch</button>}
    </div>)}
    {status&&<p role="status" className="text-xs mt-2">{status}</p>}
  </details>;
};
export default HistoricalDividendRestorePanel;
