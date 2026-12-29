import { describe,it,expect,vi,beforeEach } from 'vitest';
import {cachedSupabaseQuery,invalidateSupabaseQueryCache} from '../services/supabaseQueryCache';
import {auditChangeLog,getAuditLog,clearAuditLog,exportAuditLogAsCsv} from '../services/auditLog';
import {setNetWorthSessionOwner,listNetWorthSnapshots,pushNetWorthSnapshot,lockMonthEnd,isMonthLocked,setServerPeriodLocks} from '../services/netWorthSnapshot';
import {setWorkspaceHydrateCacheOwner,writeWorkspaceHydrateCache,readWorkspaceHydrateCache} from '../services/workspaceHydrateCache';
import {syncUserApprovalProfile,invalidateUserApprovalProfileCache} from '../services/syncUserApprovalProfile';
import {safeCsvTextCell} from '../services/safeCsvTextCell';
const owner='synthetic-owner', member='synthetic-member';
describe('private browser principal boundary',()=>{
 beforeEach(()=>{const values=new Map<string,string>();vi.stubGlobal('window',{});vi.stubGlobal('localStorage',{getItem:(k:string)=>values.get(k)??null,setItem:(k:string,v:string)=>values.set(k,v),removeItem:(k:string)=>values.delete(k)});invalidateSupabaseQueryCache();invalidateUserApprovalProfileCache();setNetWorthSessionOwner(null);setWorkspaceHydrateCacheOwner(null);});
 it('invalidated old request cannot populate or evict new user cache', async()=>{
  let finish!:(x:string)=>void;const old=cachedSupabaseQuery('shared',()=>new Promise(r=>{finish=r}));invalidateSupabaseQueryCache();let next!:(x:string)=>void;
  const newer=cachedSupabaseQuery('shared',()=>new Promise(r=>{next=r}));finish('old secret');await old;const loader=vi.fn(async()=> 'unexpected');const dedup=cachedSupabaseQuery('shared',loader);next('member own');expect(await newer).toBe('member own');expect(await dedup).toBe('member own');expect(loader).not.toHaveBeenCalled();
 });
 it('audit read/export and clear cannot cross principal or adopt unowned rows; spreadsheet formulas neutralized',()=>{
  localStorage.setItem('finova_audit_log_v1',JSON.stringify([{id:'legacy',at:'2026-01-01',summary:'unowned secret',action:'create',entity:'transaction'}]));
  auditChangeLog({userId:owner,summary:'owner unique private',action:'create',entity:'transaction'});auditChangeLog({userId:member,summary:'=1+2\n"note"',action:'create',entity:'transaction'});
  expect(getAuditLog(member).map(x=>x.summary)).toEqual(['=1+2\n"note"']);expect(getAuditLog(null)).toEqual([]);const csv=exportAuditLogAsCsv(getAuditLog(member));expect(csv).toContain('"\'=1+2');expect(csv).not.toContain('owner unique private');clearAuditLog(member);expect(getAuditLog(owner)).toHaveLength(1);expect(getAuditLog(member)).toHaveLength(0);
 });
 it('net worth and period locks scoped to active principal, old unowned history never merged',()=>{
  localStorage.setItem('finova_nw_snapshots_v1',JSON.stringify([{at:'2026-01-01',netWorth:99999}]));
  setNetWorthSessionOwner(owner);pushNetWorthSnapshot(1234);lockMonthEnd('2026-01');setServerPeriodLocks(['2026-02']);expect(listNetWorthSnapshots()[0].netWorth).toBe(1234);expect(isMonthLocked('2026-02')).toBe(true);
  setNetWorthSessionOwner(member);expect(listNetWorthSnapshots()).toEqual([]);expect(isMonthLocked('2026-01')).toBe(false);expect(isMonthLocked('2026-02')).toBe(false);pushNetWorthSnapshot(4321);pushNetWorthSnapshot(99999,undefined,undefined,null,owner);expect(listNetWorthSnapshots()[0].netWorth).toBe(4321);setNetWorthSessionOwner(owner);expect(listNetWorthSnapshots()[0].netWorth).toBe(1234);
 });
 it('workspace hydrate refuses stale writes and reads after signout or new user',()=>{
  const data={accounts:[{id:'a',name:'owner private',balance:1}],transactions:[],investments:[],investmentTransactions:[],assets:[],liabilities:[],goals:[],budgets:[],watchlist:[],settings:{}} as any;
  setWorkspaceHydrateCacheOwner(owner);writeWorkspaceHydrateCache(owner,data);expect(readWorkspaceHydrateCache(owner)?.accounts).toHaveLength(1);
  setWorkspaceHydrateCacheOwner(member);writeWorkspaceHydrateCache(owner,data);expect(readWorkspaceHydrateCache(owner)).toBeNull();expect(localStorage.getItem('finova_ws_hydrate_v1_'+owner)).toBeNull();expect(readWorkspaceHydrateCache(member)).toBeNull();
 });
 it('source CSV fields quote commas and neutralize formulas',()=>{expect(safeCsvTextCell('=1+2')).toBe("'=1+2");expect(safeCsvTextCell('a,b')).toBe('"a,b"');});
 it('approval response belonging to previous principal rejects rather than caching admin privilege',async()=>{
  const staleClient={auth:{getSession:async()=>({data:{session:null}})},rpc:()=>({maybeSingle:async()=>({data:{id:owner,role:'Admin',approved:true},error:null})})} as any;
  expect(await syncUserApprovalProfile(staleClient,member)).toEqual({row:null,rpcMissing:false,networkFailed:true});
 });
 it('permission-denied approval response never retries into an old permissive profile or table fallback',async()=>{
  const rpc=vi.fn(()=>({maybeSingle:async()=>({data:null,error:{code:'42501',message:'Approved current session required'}})}));const from=vi.fn();
  const client={auth:{getSession:async()=>({data:{session:null}})},rpc,from} as any;
  expect(await syncUserApprovalProfile(client,member)).toEqual({row:null,rpcMissing:false,networkFailed:true});expect(rpc).toHaveBeenCalledTimes(1);expect(from).not.toHaveBeenCalled();
 });
});
