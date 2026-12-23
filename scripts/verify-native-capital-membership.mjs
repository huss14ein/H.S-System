import {PGlite} from '@electric-sql/pglite';import assert from 'node:assert/strict';import {readFileSync} from 'node:fs';import {build} from 'esbuild';
const bundle=await build({entryPoints:['services/exactGroupedHistoricalSettlement.ts'],bundle:true,platform:'node',format:'esm',write:false});
const {projectGroupedHistoricalSettlement}=await import('data:text/javascript;base64,'+Buffer.from(bundle.outputFiles[0].contents).toString('base64'));
const db=new PGlite();const u='11111111-1111-4111-8111-111111111111',v='22222222-2222-4222-8222-222222222222',a='33333333-3333-4333-8333-333333333333',pf='44444444-4444-4444-8444-444444444444',anchor='55555555-5555-4555-8555-555555555555',ver='2025-01-01T00:00:00Z';
await db.exec(`
create role anon;create role authenticated;create role service_role;create schema auth;create table auth.users(id uuid primary key);
create function auth.uid() returns uuid language sql as $$select nullif(current_setting('app.uid',true),'')::uuid$$;grant usage on schema auth to authenticated,anon,service_role;grant execute on function auth.uid() to authenticated,anon,service_role;
insert into auth.users values('${u}'),('${v}');
create table public.users(id uuid primary key,role text,approved bool,signup_rejected bool);insert into public.users values('${u}','Admin',true,false),('${v}','Restricted',true,false);
create table public.accounts(id uuid primary key,user_id uuid,type text,currency text,balance numeric,owner text);insert into public.accounts values('${a}','${u}','Investment','SAR',432.17,null);
create table public.investment_portfolios(id uuid primary key,user_id uuid,account_id uuid,currency text,owner text);insert into public.investment_portfolios values('${pf}','${u}','${a}','USD',null);
create table public.reconciliation_adjustments(id uuid primary key,user_id uuid,entity_type text,entity_id uuid,effective_date date,mechanism text,status text,reversed_by_adjustment_id uuid,actual_value numeric);insert into public.reconciliation_adjustments values('${anchor}','${u}','account','${a}',timezone('Asia/Riyadh',now())::date,'reconcile_balance','noop',null,432.17);
create table public.period_locks(user_id uuid,year_month text);
create table public.investment_transactions(id uuid primary key,user_id uuid,account_id uuid,portfolio_id uuid,symbol text,type text,date text,total numeric,currency text,quantity numeric,price numeric,updated_at timestamptz,note text,idempotency_key text);
create table public.transactions(id uuid primary key,user_id uuid,amount numeric);
create table public.broker_statement_snapshots(id uuid primary key,user_id uuid,portfolio_id uuid,capital numeric,market_value numeric);
create table public.verified_trade_history_repairs(id uuid primary key,user_id uuid,portfolio_id uuid);
create table public.holdings(id uuid primary key,user_id uuid,portfolio_id uuid,quantity numeric);
create table public.investment_cost_lots(id uuid primary key,user_id uuid,portfolio_id uuid,quantity numeric);
create function public.verified_bundle_capital(p_account uuid,p_currency text) returns numeric language sql stable as $$select coalesce(sum(case when type='deposit' then total when type='withdrawal' then -total else 0 end),0) from public.investment_transactions where account_id=p_account and currency=p_currency and coalesce(note,'') not like 'reconciliation:%'$$;
`);
await db.exec(readFileSync('supabase/migrations/20261223161204_verified_native_nontrade_evidence.sql','utf8'));
await db.exec(readFileSync('supabase/migrations/20261223172625_verified_native_capital_membership.sql','utf8'));
const groups=[];let k=0;
async function row(date,type,amount,portfolio=pf,note=null){const id=crypto.randomUUID();await db.query('insert into public.investment_transactions values($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14)',[id,u,a,portfolio,'CASH',type,date,amount,'SAR','0','0',ver,note,null]);return {id,expected_updated_at:ver,expected_portfolio_id:portfolio??''};}
async function group(date,type,amount,n=1){const source_hashes=[],legacy_members=[];for(let i=0;i<n;i++){source_hashes.push((++k).toString(16).padStart(64,'a'));legacy_members.push(await row(date,type,amount,i%2===0?pf:null));}groups.push({id:crypto.randomUUID(),date,type,amount_sar:amount,source_hashes,legacy_members});}
for(let i=1;i<=52;i++){const dt=new Date(Date.UTC(2025,0,i)).toISOString().slice(0,10);await group(dt,i>=46?'withdrawal':'deposit',i>=46?'5.25':'10.50');}
await group('2025-03-19','deposit','8.125',2);
await row('2025-04-01','deposit','100.25'); // intentionally missing statement source
await row('2025-04-02','withdrawal','9.99',pf,'reconciliation:reconcile_balance:synthetic'); // never capital
const plan={id:crypto.randomUUID(),account_id:a,anchor_id:anchor,expected_cash:'432.17',groups,scope_kind:'reviewed_exact_same_date_native_capital_membership',source_currency:'SAR',manifest_hash:'b'.repeat(64)};
const txs=(await db.query('select id,date,type,total::text,currency,symbol,account_id as "accountId",portfolio_id as "portfolioId",note from public.investment_transactions')).rows;
const fp=async()=>{await db.exec('reset role');try{return (await db.query("select (select jsonb_agg(to_jsonb(t) order by id) from investment_transactions t) rows,(select jsonb_agg(to_jsonb(a) order by id) from accounts a) accounts,public.verified_bundle_capital($1,'SAR')::text capital",[a])).rows[0];}finally{await db.exec('set role authenticated');}};
await db.exec(`set role authenticated;select set_config('app.uid','${u}',false)`);
const rpc=async(name,args)=>Object.values((await db.query('select public.'+name+'('+args.map((_,i)=>'$'+(i+1)).join(',')+') as r',args)).rows[0])[0];
const preview=x=>rpc('preview_native_capital_membership',[JSON.stringify(x)]),commit=x=>rpc('commit_native_capital_membership',[JSON.stringify(x)]),read=()=>rpc('read_native_capital_membership',[a]);
const project=capital=>projectGroupedHistoricalSettlement({accountId:a,transactions:txs,tradeScopes:[],groupScopes:[],nativeScopes:[],capitalScopes:capital?[capital]:[]});
const before=await fp();let x=await preview(plan);assert.equal(x.source_count,54);assert.equal(x.groups.length,53);assert.equal(x.source_deposits_sar,'488.750');assert.equal(x.source_withdrawals_sar,'36.75');assert.equal(x.source_net_sar,'452.000');assert.equal(x.persisted,false);assert.equal((await read()).groups.length,0);assert.equal(project(null).verifiedRowCount,0);
await assert.rejects(commit(plan),/Reviewed preview changed/);const duplicate=structuredClone(plan);duplicate.groups[1].source_hashes=[duplicate.groups[0].source_hashes[0]];await assert.rejects(preview(duplicate),/Duplicate/);
const truncated=structuredClone(plan);truncated.groups[52].source_hashes.pop();truncated.groups[52].legacy_members.pop();await assert.rejects(preview(truncated),/Incomplete exact equivalent/);
const wrong=structuredClone(plan);wrong.groups[0].legacy_members[0].expected_updated_at='2024-01-01T00:00:00Z';await assert.rejects(preview(wrong),/Stale/);
plan.reviewed_preview_hash=x.reviewed_preview_hash;
await db.exec(`select set_config('app.uid','${v}',false)`);await assert.rejects(preview(plan),/Admin required/);await assert.rejects(read(),/Approved Admin/);await db.exec(`select set_config('app.uid','${u}',false)`);
await db.exec('reset role');await db.exec("create function public.synthetic_capital_fault() returns trigger language plpgsql as $$begin update public.accounts set balance=balance+1 where id=new.account_id;return new;end;$$;create trigger synthetic_capital_fault after insert on public.verified_native_capital_membership_batches for each row execute function public.synthetic_capital_fault();");await db.exec('set role authenticated');await assert.rejects(commit(plan),/Financial invariant failed/);assert.equal((await read()).groups.length,0);assert.deepEqual(await fp(),before);
await db.exec('reset role');await db.exec('drop trigger synthetic_capital_fault on public.verified_native_capital_membership_batches;drop function public.synthetic_capital_fault()');await db.exec('set role authenticated');
assert.equal((await commit(plan)).persisted,true);assert.equal((await commit(plan)).unchanged,true);const readback=await read();assert.equal(readback.groups.length,53);const result=project(readback);assert.equal(result.verifiedRowCount,54);assert.equal(result.capitalSourceLegacyRowsVerified,54);assert.equal(result.missingRowIds.length,1);assert.equal(result.excludedBasisRowIds.length,1);assert.deepEqual(result.verifiedExternalCapitalSubtotal.SAR,{numerator:'452',denominator:'1'});assert.equal(result.closingBalance,'unavailable_without_independent_complete_cutoff');assert.equal(result.rejectedCapitalClaimIds.length,0);assert.deepEqual(await fp(),before);
// Compose exact source capital and the split-normalized raw execution adapter once; no normalized gross estimate.
const splitId=crypto.randomUUID(),splitSourceId=crypto.randomUUID(),splitHash='f'.repeat(64);
const splitTxn={id:splitId,date:'2025-06-20',type:'sell',total:'19.99',currency:'USD',quantity:'2',symbol:'SPLIT_SYN',accountId:a,portfolioId:pf};
const splitFact={sourceId:splitSourceId,legacyId:splitId,sourceHash:splitHash,accountId:a,portfolioId:pf,symbol:'SPLIT_SYN',date:splitTxn.date,type:'sell',quantity:'2',cashAmount:'24.125',cashCurrency:'SAR',authority:'immutable_split_adjusted_raw_source'};
const splitScope={accountId:a,portfolioId:pf,facts:[splitFact],sourceAuthority:'immutable_split_adjusted_raw_source',completeAccountCash:false,netRealized:'unavailable'};
const scopedProject=(capital,split)=>projectGroupedHistoricalSettlement({accountId:a,transactions:[...txs,splitTxn],tradeScopes:[],groupScopes:[],nativeScopes:[],splitScopes:[split],capitalScopes:[capital]});
const composed=scopedProject(readback,splitScope);assert.equal(composed.verifiedRowCount,55);assert.equal(composed.capitalSourceLegacyRowsVerified,54);assert.equal(composed.splitLegacyRowsVerified,1);assert.deepEqual(composed.verifiedExternalCapitalSubtotal.SAR,{numerator:'452',denominator:'1'});assert.deepEqual(composed.verifiedTradeSettlementSubtotal.SAR,{numerator:'193',denominator:'8'});assert.deepEqual(composed.verifiedNativeSubtotal.SAR,{numerator:'3809',denominator:'8'});
const conflicting=structuredClone(readback);conflicting.groups[0].sourceHashes=[splitHash];const rejectedCrossClaim=scopedProject(conflicting,splitScope);assert.equal(rejectedCrossClaim.capitalSourceLegacyRowsVerified,53);assert.equal(rejectedCrossClaim.splitLegacyRowsVerified,0);assert.equal(rejectedCrossClaim.rejectedCapitalClaimIds.length,1);
const duplicated=structuredClone(readback);duplicated.groups.push(duplicated.groups[52]);assert.equal(project(duplicated).capitalSourceLegacyRowsVerified,52);
const extra=structuredClone(plan);extra.id=crypto.randomUUID();await assert.rejects(preview(extra),/Active source\/book membership/);
await db.exec('reset role');await db.query('update investment_transactions set updated_at=now() where id=$1',[groups[52].legacy_members[0].id]);await db.exec('set role authenticated');assert.equal(project(await read()).capitalSourceLegacyRowsVerified,52);
const rev=await rpc('revoke_native_capital_membership',[plan.id,anchor,'432.17','Reviewed synthetic source revision']);assert.equal(rev.ledger_mutated,false);assert.equal((await read()).groups.length,0);assert.equal((await rpc('revoke_native_capital_membership',[plan.id,anchor,'432.17','Reviewed synthetic source revision'])).already_revoked,true);
await db.exec('reset role');await db.query('update investment_transactions set updated_at=$2 where id=$1',[groups[52].legacy_members[0].id,ver]);await db.exec('set role authenticated');assert.deepEqual(await fp(),before);
await db.close();console.log('PASS exact 54 source capital movements in 53 groups, indivisible equivalent pair, missing source and noncapital basis excluded, exact subtotal, no current cash/capital/history mutation, duplicate/stale/owner/forced rollback/reversal safeguards');
