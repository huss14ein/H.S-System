import {PGlite} from '@electric-sql/pglite';import {readFileSync} from 'node:fs';import assert from 'node:assert/strict';
const db=new PGlite();const id=n=>`00000000-0000-4000-8000-${String(n).padStart(12,'0')}`;
const u=id(1),v=id(2),restricted=id(3),bank=id(10),cardA=id(11),cardB=id(12),other=id(13),anchors=[id(20),id(21),id(22)],batch=id(80),rev=id(81);
await db.exec(`
create role anon;create role authenticated;create role service_role;
create schema auth;create table auth.users(id uuid primary key);create function auth.uid() returns uuid language sql as $$select nullif(current_setting('app.uid',true),'')::uuid$$;
grant usage on schema auth to authenticated,anon,service_role;grant execute on function auth.uid() to authenticated,anon,service_role;
create table public.users(id uuid primary key,role text,approved boolean,signup_rejected boolean);
create table public.accounts(id uuid primary key,user_id uuid,type text,balance numeric,currency text,owner text,updated_at timestamptz not null default now());
create table public.investment_portfolios(id uuid primary key,user_id uuid,account_id uuid,owner text);
create table public.reconciliation_adjustments(id uuid primary key,user_id uuid,entity_type text,entity_id uuid,mechanism text,status text,reversed_by_adjustment_id uuid,effective_date date,actual_value numeric);
create table public.period_locks(user_id uuid,year_month text);
create table public.transactions(id uuid primary key,user_id uuid,date date,description text,amount numeric,type text,"accountId" uuid,category text,"budgetCategory" text,budget_category text,subcategory text,"transactionNature" text,transaction_nature text,"expenseType" text,expense_type text,category_id uuid,transfer_group_id uuid,transfer_role text,"recurringId" uuid,recurring_id uuid,"statementId" uuid,reconciliation_adjustment_id uuid,"transferGroupId" uuid,"transferRole" text,note text,status text,updated_at timestamptz not null default now(),created_at timestamptz not null default now());
create table public.investment_transactions(id uuid primary key,user_id uuid,account_id uuid,portfolio_id uuid,date text,type text,symbol text,quantity numeric,price numeric,total numeric,currency text,linked_cash_account_id uuid,note text,idempotency_key text,reconciliation_adjustment_id uuid,updated_at timestamptz default now(),unique(user_id,idempotency_key));
create table public.liabilities(id uuid primary key,user_id uuid,account_id uuid,amount numeric);
create table public.budget_shared_transactions(source_transaction_id uuid,contributor_user_id uuid);
create table public.budget_shares(shared_with_user_id uuid,category text);
create function public.touch_test() returns trigger language plpgsql as $$begin new.updated_at=clock_timestamp();return new;end$$;
create trigger touch_test before update on public.transactions for each row execute function public.touch_test();
insert into auth.users values('${u}'),('${v}'),('${restricted}');
insert into public.users values('${u}','Admin',true,false),('${v}','Admin',true,false),('${restricted}','Restricted',true,false);
insert into public.accounts(id,user_id,type,balance,currency,owner) values('${bank}','${u}','Checking',987.65,'SAR',null),('${cardA}','${u}','Credit',-123.45,'SAR',null),('${cardB}','${u}','Credit',0,'SAR',null),('${other}','${v}','Checking',10,'SAR',null);
insert into public.liabilities values(gen_random_uuid(),'${u}','${cardA}',123.45);
grant select on public.users to authenticated;alter table public.users enable row level security;create policy own_users on public.users for select to authenticated using(id=auth.uid());
`);
for(const table of ['accounts','investment_portfolios','reconciliation_adjustments','period_locks','transactions','investment_transactions','liabilities']){
 await db.exec(`alter table public.${table} enable row level security;create policy own on public.${table} for all to authenticated using(user_id=auth.uid()) with check(user_id=auth.uid());grant select,insert,update,delete on public.${table} to authenticated;`);
}
await db.exec(readFileSync('./supabase/migrations/20261222175351_historical_dividend_restoration.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261222181826_historical_transfer_restoration.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261222190600_repair_existing_historical_investment_debit.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261222195900_reclassify_false_historical_transfer.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261223170000_verified_card_payment_date_repair.sql','utf8'));
for(let i=0;i<3;i++)await db.query("insert into reconciliation_adjustments values($1,$2,'account',$3,'reconcile_balance','applied',null,(timezone('Asia/Riyadh',now()))::date,$4)",[anchors[i],u,[bank,cardA,cardB][i],[987.65,-123.45,0][i]]);
const groups=[];
for(let i=0;i<3;i++){
 const group=id(30+i),out=id(40+i*2),inn=id(41+i*2),card=i===1?cardB:cardA,amount=[61.23,87.45,99.01][i],old=['2025-05-09','2025-06-08','2025-07-24'][i],posted=['2025-05-01','2025-06-01','2025-07-01'][i];
 await db.query("insert into transactions(id,user_id,date,description,amount,type,\"accountId\",category,\"budgetCategory\",\"transferGroupId\",\"transferRole\",note,status) values($1,$2,$3,'Synthetic outgoing',$4,'expense',$5,'Transfer',null,$6,'principal_out','retain note','Approved'),($7,$2,$3,'Synthetic incoming',-$4,'income',$8,'Transfer','Transfer',$6,'principal_in',null,'Approved')",[out,u,old,-amount,bank,group,inn,card]);
 const ver=(await db.query('select id,updated_at from transactions where id in($1,$2)',[out,inn])).rows;
 groups.push({group_id:group,debit_id:out,credit_id:inn,debit_account:bank,credit_account:card,amount:String(amount),bank_amount:String(-amount),card_amount:String(amount),bank_hash:String(i+1).repeat(64),card_hash:String(i+5).repeat(64),bank_posted_date:posted,card_transaction_date:posted,card_posted_date:posted,debit_old_date:old,credit_old_date:old,debit_updated_at:ver.find(x=>x.id===out).updated_at,credit_updated_at:ver.find(x=>x.id===inn).updated_at});
}
await db.query("insert into transactions(id,user_id,date,description,amount,type,\"accountId\",category,status) values($1,$2,'2025-01-01','Unrelated',1,'income',$3,'Other','Approved')",[id(99),v,other]);
const accountRows=(await db.query('select id,balance,updated_at from accounts where user_id=$1',[u])).rows;
const accounts=accountRows.map(r=>({id:r.id,balance:r.balance,expected_updated_at:r.updated_at,anchor_id:anchors[[bank,cardA,cardB].indexOf(r.id)]}));
const snap=async()=>JSON.stringify((await db.query("select (select jsonb_agg(to_jsonb(t) order by id) from transactions t) ledger,(select jsonb_agg(to_jsonb(a) order by id) from accounts a) accounts,(select jsonb_agg(to_jsonb(l) order by id) from liabilities l) liabilities,(select jsonb_agg(to_jsonb(j) order by id) from reconciliation_adjustments j) anchors")).rows[0]);
const role=async(uid,r='authenticated')=>db.exec(`reset role;set role ${r};set app.uid='${uid}'`);
const apply=async(g=groups,a=accounts,b=batch)=>(await db.query('select public.apply_verified_card_payment_dates($1,$2::jsonb,$3::jsonb) result',[b,JSON.stringify(a),JSON.stringify(g)])).rows[0].result;
const reverse=async(versions,a=accounts,r=rev)=>(await db.query('select public.reverse_verified_card_payment_dates($1,$2,$3::jsonb,$4::jsonb) result',[r,batch,JSON.stringify(a),JSON.stringify(versions)])).rows[0].result;
const original=await snap();await role(u);
await assert.rejects(apply(groups,accounts.slice(0,2)),/scope differs/);
await assert.rejects(apply(groups.map((g,i)=>i===0?{...g,card_amount:'1.23'}:g)),/paired date-only/);
await assert.rejects(apply(groups.map((g,i)=>i===0?{...g,card_posted_date:'2025-05-02'}:g)),/paired date-only/);
await assert.rejects(apply(groups.map((g,i)=>i===0?{...g,debit_updated_at:'2020-01-01'}:g)),/Debit principal/);
await assert.rejects(apply(groups.map((g,i)=>i===1?{...g,bank_hash:groups[0].card_hash}:g)),/Duplicate/);
await assert.rejects(apply(groups,accounts.map((a,i)=>i===0?{...a,balance:'1.00'}:a)),/balance\/version differs/);
await assert.rejects(apply(groups,accounts.map((a,i)=>i===0?{...a,anchor_id:id(999)}:a)),/Same-day/);
await role(v);await assert.rejects(apply(),/Owned SAR/);await role(restricted);await assert.rejects(apply(),/Approved Admin/);await role(u,'anon');await assert.rejects(apply(),/permission denied/);await role(u,'service_role');await assert.rejects(apply(),/permission denied/);await db.exec('reset role');
await db.query("insert into period_locks values($1,'2025-06')",[u]);await role(u);await assert.rejects(apply(),/period locked/);await db.exec('reset role');await db.exec('delete from period_locks');
await db.query("insert into transactions(id,user_id,date,amount,type,\"accountId\",category,\"transferGroupId\",\"transferRole\",status) values($1,$2,'2025-05-09',-1,'expense',$3,'Transfer',$4,'fee','Approved')",[id(98),u,bank,groups[0].group_id]);await role(u);await assert.rejects(apply(),/two-leg group required/);await db.exec('reset role');await db.query('delete from transactions where id=$1',[id(98)]);
assert.equal(await snap(),original);
await db.exec(`create function public.force_test_failure() returns trigger language plpgsql as $$begin if old.id='${groups[2].credit_id}' then raise exception 'forced late failure';end if;return new;end$$;create trigger zz_force_failure before update on public.transactions for each row execute function public.force_test_failure();`);
await role(u);await assert.rejects(apply(),/forced late failure/);await db.exec('reset role');assert.equal(await snap(),original);assert.equal((await db.query('select count(*)::int n from verified_card_payment_date_batches')).rows[0].n,0);await db.exec('drop trigger zz_force_failure on public.transactions');
await role(u);assert.deepEqual(await apply(),{ok:true,already_applied:false,groups:3,cash_delta:0});assert.equal((await apply()).already_applied,true);await assert.rejects(apply(groups.map((g,i)=>i===1?{...g,bank_hash:'f'.repeat(64)}:g)),/Conflicting/);
await assert.rejects(db.query('update transactions set amount=0 where id=$1',[groups[0].debit_id]),/locked/);await assert.rejects(db.query('delete from transactions where id=$1',[groups[0].debit_id]),/locked/);
await assert.rejects(db.query("insert into transactions(id,user_id,date,amount,type,\"accountId\",category,\"transferGroupId\",\"transferRole\",status) values($1,$2,'2025-05-01',-1,'expense',$3,'Transfer',$4,'fee','Approved')",[id(98),u,bank,groups[0].group_id]),/extra legs/);
await assert.rejects(db.query('delete from verified_card_payment_date_groups'),/permission denied|Immutable/);
await db.exec('reset role');const corrected=JSON.parse(await snap()),before=JSON.parse(original);
assert.deepEqual(corrected.accounts,before.accounts);assert.deepEqual(corrected.anchors,before.anchors);assert.deepEqual(corrected.liabilities,before.liabilities);
for(const row of corrected.ledger){const old=before.ledger.find(x=>x.id===row.id);if(row.user_id===v){assert.deepEqual(row,old);continue;}const {date,updated_at,...rest}=row;const {date:oldDate,updated_at:oldVersion,...oldRest}=old;assert.deepEqual(rest,oldRest);assert.notEqual(date,oldDate);}
const versions=Object.fromEntries(corrected.ledger.filter(x=>x.user_id===u).map(x=>[x.id,x.updated_at]));
await role(v);assert.equal((await db.query('select count(*)::int n from verified_card_payment_date_groups')).rows[0].n,0);await assert.rejects(reverse(versions),/Owned original/);
await role(u);await assert.rejects(reverse({...versions,[groups[0].debit_id]:'2020-01-01'}),/version differs/);await db.exec('reset role');
await db.exec('create trigger zz_force_failure before update on public.transactions for each row execute function public.force_test_failure()');await role(u);await assert.rejects(reverse(versions),/forced late failure/);await db.exec('reset role');assert.deepEqual(JSON.parse(await snap()),corrected);assert.equal((await db.query('select count(*)::int n from verified_card_payment_date_reversals')).rows[0].n,0);await db.exec('drop trigger zz_force_failure on public.transactions');
await role(u);assert.equal((await reverse(versions)).groups,3);assert.equal((await reverse(versions)).already_reversed,true);await assert.rejects(apply(),/reversed/);await assert.rejects(db.query('update transactions set date=$1 where id=$2',['2025-01-01',groups[0].debit_id]),/locked/);
await db.exec('reset role');const restored=JSON.parse(await snap());assert.deepEqual(restored.accounts,before.accounts);assert.deepEqual(restored.anchors,before.anchors);assert.deepEqual(restored.liabilities,before.liabilities);
for(const row of restored.ledger){const old=before.ledger.find(x=>x.id===row.id);const {updated_at,...rest}=row;const {updated_at:ov,...oldRest}=old;assert.deepEqual(rest,oldRest);}
assert.equal((await db.query('select count(*)::int n from verified_card_payment_date_groups')).rows[0].n,3);assert.equal((await db.query('select count(*)::int n from verified_card_payment_date_reversals')).rows[0].n,1);
console.log('PASS actual generic SQL migration: three whole pairs/six legs date-only, amount/category/notes/account/anchors/liabilities immutable, RLS and anon/service-role denial, stale/duplicate/period/extra-leg gates, idempotency, forced late apply/reversal rollback and append-only exact archived reversal. Synthetic only.');
await db.close();
