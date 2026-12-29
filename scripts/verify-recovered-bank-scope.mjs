// Test-only. Takes a separately held private source-derived fixture; no owner records in code.
import {PGlite} from '@electric-sql/pglite';
import assert from 'node:assert/strict';
import {readFileSync,writeFileSync,mkdirSync} from 'node:fs';
import {join} from 'node:path';
import {randomUUID} from 'node:crypto';
const dir=process.argv[2];if(!dir)throw Error('Supply separately retained private fixture directory');
const read=n=>JSON.parse(readFileSync(join(dir,n),'utf8'));
const cases=read('bank-cases.json'),observations=read('rajhi-observations.json'),plans=read('recovery-plans.json'),anchor=read('rajhi-anchor.json');
const owner=plans[0].owner,cust=randomUUID(),reviewer=randomUUID(),member=randomUUID();
const db=new PGlite(join(dir,'isolated-db'));
const q=async(s,a=[]) => (await db.query(s,a)).rows;
const role=async(uid,r='authenticated')=>{await db.exec('reset role');await db.query("select set_config('app.uid',$1,false)",[uid]);await db.exec('set role '+r);};
const reset=()=>db.exec('reset role');
const snapshot=async()=>{await reset();return (await q('select public.recovered_bank_scope_snapshot($1) s',[owner]))[0].s;};
const insert=async(table,obj)=>db.query('insert into public.'+table+' select * from jsonb_populate_record(null::public.'+table+',$1::jsonb)',[JSON.stringify(obj)]);
try{
await db.exec(`
create role anon;create role authenticated;create role service_role;create schema auth;create table auth.users(id uuid primary key,email text);
create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('app.uid',true),'')::uuid$$;
grant usage on schema auth to authenticated,anon,service_role;
grant execute on function auth.uid() to authenticated,anon,service_role;
create table public.users(id uuid primary key,role text,approved bool,signup_rejected bool,email text,name text);
create table public.accounts(id uuid primary key,name text not null,type text not null,owner text,balance numeric not null,user_id uuid not null,currency text,created_at timestamptz default now(),updated_at timestamptz default now(),bucket_type text,account_role text,platform_details jsonb,linked_account_ids uuid[]);
create table public.transactions(id uuid primary key,date date not null,note text,type text not null,amount numeric not null,status text not null,user_id uuid not null,category text,"accountId" uuid not null references public.accounts(id),created_at timestamptz default now(),updated_at timestamptz default now(),category_id uuid,description text,"expenseType" text,"recurringId" uuid,"statementId" uuid,subcategory text,expense_type text,recurring_id uuid,"transferRole" text,transfer_role text,"budgetCategory" text,budget_category text,"transferGroupId" uuid,rejection_reason text,"transactionNature" text,transfer_group_id uuid,transaction_nature text,reconciliation_adjustment_id uuid,historical_transfer_restoration_id uuid,historical_false_transfer_reclassification_id uuid);
create table public.investment_transactions(id uuid primary key,date text,note text,type text,price numeric,total numeric,symbol text,user_id uuid,currency text,quantity numeric,account_id uuid,created_at timestamptz,updated_at timestamptz,portfolio_id uuid,idempotency_key text,verified_source_hash text,linked_cash_account_id uuid,verified_execution_rank integer,verified_broker_cash_sar numeric,reconciliation_adjustment_id uuid,verified_trade_history_repair_id uuid,historical_dividend_restoration_id uuid,historical_transfer_restoration_id uuid,historical_external_contribution_id uuid,historical_false_transfer_reclassification_id uuid);
create table public.investment_portfolios(id uuid primary key,user_id uuid,account_id uuid);
create table public.holdings(id uuid primary key,user_id uuid,portfolio_id uuid,quantity numeric);
create table public.investment_cost_lots(id uuid primary key,user_id uuid,portfolio_id uuid,quantity numeric);
create table public.reconciliation_adjustments(id uuid primary key,user_id uuid,delta numeric,reason text,status text,symbol text,currency text,metadata jsonb,entity_id uuid,mechanism text,account_id uuid,created_at timestamptz,entity_type text,actual_value numeric,before_value numeric,portfolio_id uuid,effective_date date,idempotency_key text,cost_basis_total numeric,reverses_adjustment_id uuid,generated_transaction_id uuid,reversed_by_adjustment_id uuid,generated_investment_transaction_id uuid);
create table public.period_locks(user_id uuid,year_month text);
create table public.account_shares(id uuid primary key,account_id uuid,owner_user_id uuid,shared_with_user_id uuid,show_balance bool);
create table public.budget_shares(owner_user_id uuid,shared_with_user_id uuid,category text);
create table public.budget_shared_transactions(owner_user_id uuid,contributor_user_id uuid,source_transaction_id uuid,budget_category text,amount numeric,status text,transaction_date date,created_at timestamptz);
create table public.rewards_tx_links(user_id uuid,financial_tx_id text);
alter table public.accounts enable row level security;alter table public.transactions enable row level security;
grant select on public.accounts,public.transactions to authenticated;
create policy owner_accounts on public.accounts for select to authenticated using(user_id=auth.uid());
create policy owner_transactions on public.transactions for select to authenticated using(user_id=auth.uid());
`);
for(const [id,r] of [[owner,'Admin'],[cust,'Admin'],[reviewer,'Admin'],[member,'Restricted']]){await db.query('insert into auth.users(id) values($1)',[id]);await db.query('insert into users values($1,$2,true,false,$3,$4)',[id,r,'local-uat@localhost.invalid','Local UAT']);}
for(const a of cases.book.accounts)await insert('accounts',a);
const seen=new Set();for(const t of [...cases.book.transactions,...observations.book])if(!seen.has(t.id)){await insert('transactions',t);seen.add(t.id);}
await insert('investment_transactions',cases.book.investment);await insert('reconciliation_adjustments',anchor.anchor);assert.equal(anchor.locks,0);
for(const s of cases.book.share_topology)await db.query('insert into account_shares values($1,$2,$3,$4,$5)',[randomUUID(),s.account_id,owner,member,s.show_balance]);
for(const c of cases.book.shared_categories)await db.query('insert into budget_shares values($1,$2,$3)',[owner,member,c]);
assert.equal(cases.book.target_budget_links,0);assert.equal(cases.book.target_rewards,0);
await db.exec(readFileSync(new URL('../supabase/test-only/recovered_bank_account_scope.sql',import.meta.url),'utf8'));
await db.exec('grant usage on schema auth to finova_source_custodian,finova_source_reviewer;grant execute on function auth.uid() to finova_source_custodian,finova_source_reviewer');
await db.exec(readFileSync(new URL('../supabase/migrations/20260328134000_fix_shared_accounts_return_text_types.sql',import.meta.url),'utf8'));await db.exec(readFileSync(new URL('../supabase/migrations/20260527120000_fix_shared_budget_consumed_date_trim.sql',import.meta.url),'utf8'));
const memberBudget=async()=>{await role(member);const x=await q('select * from public.get_shared_budget_consumed_for_me(null,null,$1,$2)',['2026-10-01','2026-10-31']);await reset();return x;};const initialMemberBudget=await memberBudget();const results=[];let initial=await snapshot();
for(const p of plans){
 const prev=await snapshot(),bytes=readFileSync(p.doc),att=p.attestation?readFileSync(p.attestation):null;
 await role(cust,'finova_source_custodian');
 await assert.rejects(db.query('select public.retain_recovered_bank_scope($1,$2,$3::jsonb,$4,$5)',[p.review_id,owner,JSON.stringify(p.plan),Buffer.from('wrong'),att]),/original source/);
 const digest=(await q('select public.retain_recovered_bank_scope($1,$2,$3::jsonb,$4,$5) d',[p.review_id,owner,JSON.stringify(p.plan),bytes,att]))[0].d;
 await assert.rejects(db.query('select public.confirm_recovered_bank_scope($1,$2,$3,$4)',[p.review_id,digest,bytes,att]),/permission denied/);
 await role(reviewer,'finova_source_reviewer');await q('select public.confirm_recovered_bank_scope($1,$2,$3,$4)',[p.review_id,digest,bytes,att]);await reset();
 if(p===plans[0]){await db.exec('begin');await q('update transactions set note=$1 where id=$2',['local disposable stale variant',observations.book[0].id]);await role(owner);await assert.rejects(db.query('select public.apply_recovered_bank_scope($1,$2)',[p.review_id,digest]),/Reviewed source graph stale/);await db.exec('rollback;reset role');assert.deepEqual(await snapshot(),prev);}
 const shouldHold=p.plan.mode==='single_owner_deposit_quarantine'&&cases.book.shared_categories.some(c=>c.toLowerCase()==='dining & entertainment');
 if(shouldHold){await role(owner);const result=(await q('select public.apply_recovered_bank_scope($1,$2) r',[p.review_id,digest]))[0].r;assert.equal(result.status,'held_shared_budget_attribution');assert.equal((await q('select public.apply_recovered_bank_scope($1,$2) r',[p.review_id,digest]))[0].r.status,'held_shared_budget_attribution');const readback=(await q('select public.read_recovered_bank_scope($1) r',[p.plan.account_id]))[0].r;assert.equal(readback.held_source_count,p.plan.rows.length);assert.equal(readback.source_count,0);assert.equal(readback.holds[0].blocks_account_application,true);assert.deepEqual(await snapshot(),prev);assert.deepEqual(await memberBudget(),initialMemberBudget);await role(member);await assert.rejects(db.query('select public.read_recovered_bank_scope($1)',[p.plan.account_id]),/Owner-only/);await reset();results.push({name:p.name,result,readbackCount:0,heldSourceCount:readback.held_source_count,memberHistoricalBudgetUnchanged:true,idempotent:true,memberDenied:true});continue;}
 const safe=p.review_id.replaceAll('-','');await db.exec(`create function public.test_fault_${safe}() returns trigger language plpgsql as $$begin if new.review_id='${p.review_id}'::uuid and (select count(*) from public.recovered_bank_scope_rows where review_id=new.review_id)>=${p.plan.rows.length-1} then raise exception 'forced source atomic rollback';end if;return new;end$$;create trigger test_fault before insert on public.recovered_bank_scope_rows for each row execute function public.test_fault_${safe}()`);
 await role(owner);await assert.rejects(db.query('select public.apply_recovered_bank_scope($1,$2)',[p.review_id,digest]),/forced source atomic rollback/);assert.deepEqual(await snapshot(),prev);assert.equal((await q('select count(*)::int n from recovered_bank_scope_commits where review_id=$1',[p.review_id]))[0].n,0);await db.exec('drop trigger test_fault on public.recovered_bank_scope_rows;drop function public.test_fault_'+safe+'()');
 await role(owner);const result=(await q('select public.apply_recovered_bank_scope($1,$2) r',[p.review_id,digest]))[0].r;assert.equal(result.source_count,p.plan.rows.length);assert.equal(result.current_cash_delta,'0.00');assert.equal(result.source_closing,p.plan.closing);assert.equal(result.new_source_account_value,p.plan.mode==='new_issuer_checking'?p.plan.closing:'0.00');assert.equal((await q('select public.apply_recovered_bank_scope($1,$2) r',[p.review_id,digest]))[0].r.status,'already_applied');
 const readback=(await q('select public.read_recovered_bank_scope($1) r',[p.plan.account_id]))[0].r;assert.equal(readback.source_count,readback.current_identity_count);assert.equal(readback.economic_counterpart_claim,false);assert.equal(readback.whole_account_release,false);if(p.plan.mode==='confirmed_external_outlay'){assert.ok(readback.holds.some(h=>h.reason==='owner_future_third_party_reimbursement_review_nonledger'&&!h.blocks_account_application));assert.equal(readback.held_source_count,0);}
 const after=await snapshot();assert.deepEqual(after.investment,prev.investment);assert.deepEqual(after.anchors,prev.anchors);assert.deepEqual(after.account_shares,prev.account_shares);assert.deepEqual(after.budget_shares,prev.budget_shares);assert.deepEqual(after.budget_links,prev.budget_links);assert.deepEqual(after.reward_links,prev.reward_links);
 if(p.plan.mode==='source_identity_observation')assert.deepEqual(after,prev);
 await role(member);assert.equal((await q('select count(*)::int n from transactions'))[0].n,0);await assert.rejects(db.query('select public.read_recovered_bank_scope($1)',[p.plan.account_id]),/Owner-only/);await reset();
 results.push({name:p.name,result,readbackCount:readback.source_count,exactCurrentIdentity:readback.current_identity_count,lateRollback:true,idempotent:true,memberDenied:true});
}
const after=await snapshot();assert.deepEqual(await memberBudget(),initialMemberBudget);const holds=await q("select c.mode,count(*)::int n from recovered_bank_scope_legacy l join recovered_bank_scope_commits c on c.review_id=l.review_id group by c.mode order by 1");assert.equal(holds.reduce((s,x)=>s+x.n,0),plans.filter(p=>!results.some(r=>r.name===p.name&&r.result.status==='held_shared_budget_attribution')).reduce((s,p)=>s+p.plan.legacy_ids.length,0));
const bonus=plans.find(x=>x.plan.mode==='confirmed_missing_bonus'),bonusRow=(await q('select amount::text,category,status from transactions where id=$1',[bonus.plan.rows[0].transaction_id]))[0];assert.equal(Number(bonusRow.amount),Number(bonus.plan.rows[0].amount));assert.equal(bonusRow.category,'Bonus');assert.equal(bonusRow.status,'Approved');
assert.deepEqual(after.investment,initial.investment);assert.deepEqual(after.anchors,initial.anchors);assert.deepEqual(after.account_shares,initial.account_shares);assert.deepEqual(after.budget_shares,initial.budget_shares);
writeFileSync(join(dir,'recovered-bank-scope-proof.json'),JSON.stringify({result:results,holds,sourceDocumentsVerified:true,unrelatedFinancialRecordsPreserved:true,sourceOnlyCounterpartsHeld:true,memberHistoricalBudgetUnchanged:true,initialMemberBudget,wholePriorCandidateRecovered:false},null,2));
console.log('ACTUAL RECOVERED BANK SOURCE SCOPES PASS',JSON.stringify(results.map(x=>({name:x.name,count:x.result.source_count,closing:x.result.source_closing,cashDelta:x.result.current_cash_delta}))));
}catch(e){console.error('FAIL',e.message,e.where||'',e.detail||'',e.position,e.stack?.split('\n').slice(0,4).join('\n'));process.exitCode=1;}
finally{await db.close();}
