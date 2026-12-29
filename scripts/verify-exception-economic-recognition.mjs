// TEST ONLY: synthetic fixtures. Actual owner source cases are verified separately.
import {PGlite} from '@electric-sql/pglite';import assert from 'node:assert/strict';import {readFileSync} from 'node:fs';import {createHash} from 'node:crypto';
const db=new PGlite(),id=n=>'00000000-0000-4000-8000-'+String(n).padStart(12,'0'),u=id(1),member=id(2),cust=id(3),rev=id(4),a=id(5),q=(s,v=[])=>db.query(s,v).then(r=>r.rows),sha=v=>createHash('sha256').update(v).digest('hex'),dt='2026-01-03';
const role=async(x,r='authenticated')=>{await db.exec('reset role');await q("select set_config('app.uid',$1,false)",[x]);await db.exec('set role '+r);};
try{
 await db.exec(`create role anon;create role authenticated;create role service_role;create role finova_source_custodian;create role finova_source_reviewer;create schema auth;create table auth.users(id uuid primary key);create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('app.uid',true),'')::uuid$$;grant usage on schema auth to authenticated,finova_source_custodian,finova_source_reviewer;grant execute on function auth.uid() to authenticated,finova_source_custodian,finova_source_reviewer;create table public.users(id uuid primary key,role text,approved boolean,signup_rejected boolean);create table public.accounts(id uuid primary key,user_id uuid,name text,type text,currency text,balance numeric);create table public.transactions(id uuid primary key,user_id uuid,"accountId" uuid,amount numeric,status text,date date,category text,type text,subcategory text,"budgetCategory" text,budget_category text,category_id uuid,"transferGroupId" uuid,transfer_group_id uuid,"transferRole" text,transfer_role text,reconciliation_adjustment_id uuid,historical_transfer_restoration_id uuid,historical_false_transfer_reclassification_id uuid,"recurringId" uuid,recurring_id uuid,note text,description text,updated_at timestamptz default now());create table public.account_shares(account_id uuid);create table public.budget_shared_transactions(source_transaction_id uuid);create table public.budget_shares(owner_user_id uuid,shared_with_user_id uuid,category text);create table public.rewards_tx_links(user_id uuid,financial_tx_id text);create table public.period_locks(user_id uuid,year_month text);`);
 for(const [x,r] of [[u,'Admin'],[member,'Restricted'],[cust,'Admin'],[rev,'Admin']]){await q('insert into auth.users values($1)',[x]);await q('insert into users values($1,$2,true,false)',[x,r]);}
 await q("insert into accounts values($1,$2,'Synthetic SAR account','Checking','SAR',500)",[a,u]);
 for(const [n,amt] of [[10,'-100.01'],[11,'40.01'],[12,'60.00'],[13,'-20.00'],[14,'-45.00'],[15,'20.00'],[16,'0.01'],[17,'-40.00']])await q('insert into transactions(id,user_id,"accountId",amount,status,date,category,type,description) values($1,$2,$3,$4,\'Approved\',$5,\'Synthetic original category\',$6,\'Synthetic original movement\')',[id(n),u,a,amt,dt,amt.startsWith('-')?'expense':'income']);
 await db.exec(readFileSync('supabase/migrations/20261225100000_third_party_reimbursement_cases.sql','utf8'));await db.exec(readFileSync('supabase/test-only/recovered_exceptional_movement_cases.sql','utf8'));

 await db.exec(readFileSync('supabase/test-only/recovered_exceptional_economic_recognition.sql','utf8'));
 const baseline=await q("select jsonb_agg(to_jsonb(t) - 'updated_at' order by id)::text v from transactions t");
 const src=Buffer.from('synthetic bank native rows'),terms=Buffer.from('synthetic independently verified terms'),docs=[src,terms];
 const create=async(n,k)=>{await role(u);await q('select exception_case_create($1,$2,$3,$4,$5)',[id(n),k,'Synthetic '+k,'Synthetic review',false]);};
 const link=async(c,n,t,k,m)=>{await role(u);await q('select exception_link_booked($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11)',[id(n),id(c),id(t),k,m,dt,sha(src),String(t),sha('synthetic row'+t),null,true]);};
 const retain=async(c,n,mode)=>{await role(cust,'finova_source_custodian');return (await q('select exception_economic_retain($1,$2,$3::jsonb,$4::bytea[]) v',[id(n),u,JSON.stringify({case_id:id(c),mode,basis_sha:sha(terms),documents:docs.map(x=>({sha:sha(x)}))}),docs]))[0].v;};
 const confirm=async(n,d)=>{await role(rev,'finova_source_reviewer');await q('select exception_economic_confirm($1,$2,$3::bytea[])',[id(n),d,docs]);};
 const apply=async(n,d)=>{await role(u);return (await q('select exception_economic_apply($1,$2) v',[id(n),d]))[0].v;};
 const status=async()=>{await role(u);return (await q('select exception_economic_status() v'))[0].v;};
 const reverse=async(n)=>{await role(u);return q('select exception_economic_reverse($1,$2,true)',[id(n),'Synthetic owner reversal']);};
 await create(100,'insurance_refundable');await link(100,110,10,'outlay','100.01');await link(100,111,11,'return','40.01');
 let d=await retain(100,200,'refundable_principal');await confirm(200,d);await apply(200,d);
 assert.equal((await status())[0].outstanding_principal_minor,'6000');assert.equal((await status())[0].unvalued_principal_held,true);
 await link(100,112,12,'return','60.00');assert.equal((await status())[0].unresolved_recognition_held,true);
 let d2=await retain(100,201,'refundable_principal');await confirm(201,d2);await apply(201,d2);assert.equal((await status()).every(x=>!x.unvalued_principal_held&&!x.unresolved_recognition_held),true);
 await assert.rejects(()=>reverse(200),/dependent/);await reverse(201);await reverse(200);
 await create(101,'merchant_refund');await link(101,113,13,'outlay','20.00');await assert.rejects(()=>retain(101,202,'same_day_full_cancellation'),/Partial ordinary refund/);await link(101,115,15,'return','20.00');
 let d3=await retain(101,202,'same_day_full_cancellation');await confirm(202,d3);
 await db.exec('reset role');await db.exec(`create function public.fail_late_synthetic() returns trigger language plpgsql as $$begin if new.id='00000000-0000-4000-8000-000000000015' then raise exception 'Synthetic late failure';end if;return new;end$$;create trigger zz_fail_late before update on transactions for each row execute function fail_late_synthetic()`);
 await assert.rejects(()=>apply(202,d3),/Synthetic late failure/);await db.exec('reset role');assert.equal((await q('select count(*)::int c from exception_economic_commits where id=$1',[id(202)]))[0].c,0);assert.deepEqual(await q("select jsonb_agg(to_jsonb(t) - 'updated_at' order by id)::text v from transactions t"),baseline);await db.exec('drop trigger zz_fail_late on transactions');await apply(202,d3);
 await db.exec('reset role');await assert.rejects(()=>q("update transactions set amount=99 where id=$1",[id(13)]),/Reverse independently/);await role(u);await assert.rejects(()=>q('select exception_void_evidence($1,$2,true)',[id(115),'Synthetic attempted void']),/Reverse verified economic/);
assert.equal((await apply(202,d3)).status,'already_applied');
 await role(member);assert.deepEqual((await q('select exception_economic_status() v'))[0].v,[]);await assert.rejects(()=>q('select exception_economic_apply($1,$2)',[id(202),d3]),/Approved owner/);
 await reverse(202);await db.exec('reset role');
 assert.deepEqual(await q("select jsonb_agg(to_jsonb(t) - 'updated_at' order by id)::text v from transactions t"),baseline);
 console.log('PASS exact principal partial and later settlement, dependent reversal, same-day full cancellation, partial held, idempotence, member isolation, exact original restoration');
}catch(e){console.error(e.message,e.where??'');process.exitCode=1;}finally{await db.exec('reset role');await db.close();}
