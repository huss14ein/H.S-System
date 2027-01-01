import {PGlite} from '@electric-sql/pglite';import {readFileSync} from 'node:fs';import {randomUUID} from 'node:crypto';import assert from 'node:assert/strict';
const productionProfile=process.env.FINOVA_TEST_PRODUCTION_PROFILE==='1';
const db=new PGlite(),u=randomUUID(),m=randomUUID(),other=randomUUID(),a=randomUUID(),b=randomUUID(),c=randomUUID(),fx=randomUUID(),ma=randomUUID(),l=randomUUID(),cat=randomUUID(),q=(s,p=[])=>db.query(s,p),one=async(s,p=[])=>Object.values((await q(s,p)).rows[0])[0];const role=async id=>{await db.exec('reset role');await q("select set_config('app.uid',$1,false)",[id]);await db.exec('set role authenticated');};const reset=()=>db.exec('reset role');
try{
await db.exec(`create role anon;create role authenticated;create role service_role;create schema auth;create table auth.users(id uuid primary key);create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('app.uid',true),'')::uuid$$;create table users(id uuid primary key,approved boolean,signup_rejected boolean,role text);create table accounts(id uuid primary key,user_id uuid,type text,currency text,owner text,balance numeric,name text,updated_at timestamptz);create table liabilities(id uuid primary key,user_id uuid,account_id uuid,type text,status text,owner text,amount numeric,updated_at timestamptz);create table transactions(id uuid primary key default gen_random_uuid(),user_id uuid,date date,description text,amount numeric,type text,category text,"accountId" uuid,"budgetCategory" text,budget_category text,subcategory text,"transactionNature" text,transaction_nature text,"expenseType" text,expense_type text,status text,note text,rejection_reason text,"transferGroupId" uuid,transfer_group_id uuid,"transferRole" text,transfer_role text,"recurringId" uuid,recurring_id uuid,"statementId" uuid,reconciliation_adjustment_id uuid,historical_transfer_restoration_id uuid,historical_false_transfer_reclassification_id uuid,updated_at timestamptz);
create table budget_shared_transactions(id uuid primary key default gen_random_uuid(),owner_user_id uuid,contributor_user_id uuid,contributor_email text,source_transaction_id uuid,budget_category text,amount numeric,transaction_date date,description text,status text);create table budget_shares(owner_user_id uuid,shared_with_user_id uuid,category text);create table account_shares(account_id uuid,owner_user_id uuid,shared_with_user_id uuid,show_balance boolean);create table budgets(id uuid,user_id uuid,category text);create table categories(id uuid,name text);create table permissions(user_id uuid,category_id uuid);create table period_locks(user_id uuid,year_month text);create table synthetic_source(account_id uuid,user_id uuid,owner_cutoff date);create function read_my_complete_bank_economic_reconciliations() returns jsonb language sql stable as $$select coalesce(jsonb_agg(to_jsonb(x)),'[]') from public.synthetic_source x where user_id=auth.uid()$$;grant usage on schema auth to authenticated;create table reimbursement_payment_intents(transaction_id uuid);`);
await q("insert into auth.users values($1),($2),($3)",[u,m,other]);await q("insert into users values($1,true,false,'Admin'),($2,true,false,'Restricted'),($3,true,false,'Admin')",[u,m,other]);await q("insert into accounts values($1,$2,'Checking','SAR',null,1000.125,'Bank',null),($3,$2,'Savings','SAR',null,100,'Savings',null),($4,$2,'Credit','SAR',null,-500,'Card',null),($5,$2,'Checking','USD',null,100,'USD Bank',null),($6,$7,'Checking','SAR',null,200,'Member Bank',null)",[a,u,b,c,fx,ma,m]);await q("insert into liabilities values($1,$2,$3,'Credit Card','Active',null,-500,null)",[l,u,c]);await q("insert into categories values($1,'Groceries')",[cat]);await q("insert into budgets values($1,$2,'Groceries')",[randomUUID(),u]);await q("insert into permissions values($1,$2)",[m,cat]);await q("insert into budget_shares values($1,$2,'Groceries')",[u,m]);
await db.exec(readFileSync('supabase/test-only/finova_manual_dated_ledger.sql','utf8'));await db.exec('grant select,update,delete on transactions to authenticated');
const today=await one("select timezone('Asia/Riyadh',now())::date::text");const old=await one("select (timezone('Asia/Riyadh',now())::date-5)::text");const ref=(op,acc,amt,desc,extra={})=>({operation:op,date:old,description:desc,account_id:acc,amount:amt,category:op==='expense'?'Groceries':'Salary',budgetCategory:op==='expense'?'Groceries':null,source_reference:desc,confirmed:true,...extra});const create=(id,p)=>one('select create_my_manual_ledger_event($1,$2::jsonb)',[id,JSON.stringify(p)]),change=(id,t,p)=>one('select apply_my_manual_ledger_transition($1,$2,$3::jsonb)',[id,t,JSON.stringify({confirmed:true,...p})]);const balance=id=>one("select balance::text from accounts where id=$1",[id]);

await db.exec(`create table settings(user_id uuid primary key,month_start_day int);alter table budgets add primary key (id),add column year int,add column period text,add column "limit" numeric;create table investment_transactions(id uuid primary key,user_id uuid,date date,amount numeric);create table installment_plans(user_id uuid,status text);create function public.finova_job_owner(u uuid) returns boolean language sql stable security definer set search_path='' as $$select exists(select 1 from public.users where id=u and approved and role='Admin')$$;`);
await q("insert into settings values($1,28),($2,28),($3,28)",[u,m,other]);
await db.exec(readFileSync('supabase/test-only/finova_fiscal_period_closing.sql','utf8'));
const threshold=readFileSync('supabase/test-only/finova_source_threshold_alerts.sql','utf8');
for(const name of ['finova_threshold_amount','finova_threshold_date','finova_threshold_domain_result','finova_threshold_budget_window'])await db.exec(threshold.match(new RegExp('create function public\\.'+name+'[\\s\\S]+?\\$\\$;'))[0]);
await db.exec(readFileSync('supabase/test-only/finova_annual_budget_attribution.sql','utf8'));
if(productionProfile){
 const file=(name)=>readFileSync(name,'utf8');
 const extract=(path,schema,name)=>{const pattern='create (?:or replace )?function '+schema+'\\.'+name+'\\([\\s\\S]*?\\$\\$;';const m=file(path).match(new RegExp(pattern,'i'));assert.ok(m,'Missing production base '+name);return m[0].replace(/^create function/i,'create or replace function')};
 const phase='supabase/releases/20261229/062-115.sql',security='supabase/releases/20261229/116-118.sql',base='supabase/releases/20261229/001-033.sql';
 await db.exec(`alter table transactions alter column amount type numeric(24,6);create schema finova_security;revoke all on schema finova_security from public,anon,authenticated,service_role;
 create table finova_security.guarded_rpc_inventory(original_signature text primary key,original_schema text,original_name text,result_type text,input_arguments text,was_service_executable boolean,protected_at timestamptz default now());
 alter table finova_security.guarded_rpc_inventory enable row level security;
 create function auth.jwt() returns jsonb language sql stable as $$select jsonb_build_object('role','authenticated','aal','aal1')$$;
 create table auth.mfa_factors(user_id uuid,status text);
 create function public.finova_session_identity_allowed() returns boolean language sql stable as $$select auth.uid() is not null and coalesce(current_setting('app.session_allowed',true),'true')='true'$$;
 create table public.finova_salary_budget_plan_activation(user_id uuid,fiscal_year int,plan_digest text,effective_from date,effective_through date);
 create table public.finova_salary_budget_plan_review(user_id uuid,fiscal_year int,plan jsonb);
 create function public.finova_salary_plan_digest(p jsonb) returns text language sql immutable as $$select md5(p::text)$$;`);
 for(const [path,schema,name] of [[base,'public','finova_job_owner'],[security,'public','finova_approved_session'],[security,'finova_security','assert_approved_rpc_caller'],[phase,'public','finova_salary_plan_for_date'],[phase,'public','finova_manual_lines']])await db.exec(extract(path,schema,name));
 const original=await one("select pg_get_functiondef('public.create_my_manual_ledger_event(uuid,jsonb)'::regprocedure)");
 await db.exec(original.replace('CREATE OR REPLACE FUNCTION public.create_my_manual_ledger_event(','CREATE FUNCTION finova_security.create_my_manual_ledger_event('));
 await db.exec("revoke all on function finova_security.create_my_manual_ledger_event(uuid,jsonb),finova_security.assert_approved_rpc_caller() from public,anon,authenticated,service_role;create or replace function public.create_my_manual_ledger_event(p_id uuid,p_req jsonb) returns jsonb language plpgsql security definer set search_path='' as $$begin perform finova_security.assert_approved_rpc_caller(); return finova_security.create_my_manual_ledger_event($1,$2); end$$;");
 const release=file('supabase/releases/20270101-budget-period/001.sql');
 await db.exec(release);
 assert.equal(await one("select count(*)::int from finova_security.guarded_rpc_inventory"),3);
 for(const name of ['read_my_budget_period_attributions()','change_my_budget_period_attribution(uuid,date,numeric,int,text,jsonb,text,boolean)','create_my_manual_ledger_event_with_budget_period(uuid,jsonb,jsonb,text)']){
  assert.equal(await one("select has_function_privilege('authenticated', $1, 'EXECUTE')",['public.'+name]),true);
  assert.equal(await one("select has_function_privilege('anon', $1, 'EXECUTE')",['public.'+name]),false);
  assert.equal(await one("select has_function_privilege('service_role', $1, 'EXECUTE')",['public.'+name]),false);
  assert.equal(await one("select has_function_privilege('authenticated', $1, 'EXECUTE')",['finova_security.'+name]),false);
 }
 await role(u);await q("select set_config('app.session_allowed','false',false)");
 await assert.rejects(one('select read_my_budget_period_attributions()'),/Approved current session required/);
 await assert.rejects(one("select create_my_manual_ledger_event_with_budget_period($1,'{}'::jsonb,'[]'::jsonb,'synthetic denied')",[randomUUID()]),/Approved current session required/);
 await q("select set_config('app.session_allowed','true',false)");await reset();
 // A repeated deployment is a no-op failure, not an overwrite.
 await assert.rejects(db.exec(release),/base routine differs|schema already exists/);await db.exec('rollback');
 console.log('PASS production-profile release fingerprint and current-session RPC boundary');
}else await db.exec(readFileSync('supabase/test-only/finova_future_budget_period.sql','utf8'));
// Clock-relative input stays inside the manual historical posting window.
const dt=old;
const target=await one("select case when $1::date < public.finova_budget_cycle_start($1::date,28) then public.finova_budget_cycle_start($1::date,28) else public.finova_budget_cycle_start(($1::date+interval '1 month')::date,28) end::text",[dt]);
const target2=await one("select public.finova_budget_cycle_start(($1::date+interval '1 month')::date,28)::text",[target]);
const req=ref('expense',a,'824.37','Synthetic service advance',{date:dt});
const intent=[{cycle_start:target,amount_minor:'82437'}];
const createFuture=(id,req,alloc=intent)=>one('select create_my_manual_ledger_event_with_budget_period($1,$2::jsonb,$3::jsonb,$4)',[id,JSON.stringify(req),JSON.stringify(alloc),'Synthetic advance payment']);
const id=randomUUID();
await role(m);await assert.rejects(createFuture(id,req),/Approved owner/);
await role(u);await assert.rejects(createFuture(id,req,[{cycle_start:target,amount_minor:'82438'}]),/exceeds/);
await reset();assert.equal(await balance(a),'1000.125');assert.equal(await one('select count(*)::int from transactions'),0);
await role(u);const posted=await createFuture(id,req);assert.equal(posted.budget_period_attribution.amount_minor,'82437');assert.equal(posted.budget_period_attribution.actual_date,dt);
assert.equal((await createFuture(id,req)).idempotent,true);
await assert.rejects(createFuture(id,req,[{cycle_start:target2,amount_minor:'82437'}]),/different movement/);
const read=await one('select read_my_budget_period_attributions()');assert.equal(read.allocations.length,1);assert.equal(read.allocations[0].amount_minor,'82437');assert.equal(read.allocations[0].allocations[0].cycle_start,target);
await reset();assert.equal(await balance(a),'175.755');assert.equal(await one('select count(*)::int from transactions'),1);assert.equal(await one('select date::text from transactions where id=$1',[posted.transaction_id]),dt);
await role(u);const changed=await one("select change_my_budget_period_attribution($1,$2,$3,1,'reverse','[]'::jsonb,'Reversing reviewed allocation',true)",[posted.transaction_id,dt,82437]);assert.equal(changed.state,'reversed');
const split=await one("select change_my_budget_period_attribution($1,$2,$3,2,'allocate',$4::jsonb,'Split actual future budget',true)",[posted.transaction_id,dt,82437,JSON.stringify([{cycle_start:target,amount_minor:'50000'},{cycle_start:target2,amount_minor:'32437'}])]);assert.equal(split.revision,3);
await reset();assert.equal(await balance(a),'175.755');assert.equal(await one('select count(*)::int from transactions'),1);
await assert.rejects(q('update transactions set amount=-999 where id=$1',[posted.transaction_id]),/Reverse active budget-period|direct edit/);
// The threshold service must show the same budget spend as the FE.
// Restrict the synthetic scope to one eligible bank with complete coverage.
await q('delete from budget_shares where owner_user_id=$1',[u]);
await q('delete from accounts where user_id=$1 and id<>$2',[u,a]);
const prevStart=await one("select public.finova_budget_cycle_start(($1::date-interval '1 month')::date,28)::text",[target]);
const prevEnd=await one("select ($1::date-1)::text",[target]);
const targetEnd=await one("select ($1::date-1)::text",[target2]);
const scope=async(lo,hi,issuer=prevStart)=>one('select finova_threshold_budget_window($1,$2,$3,$4::jsonb,$5::jsonb)',[u,lo,hi,JSON.stringify([{account_id:a,status:'complete_source_account_economic_ledger',issuer_start:issuer,owner_cutoff:hi,classification_open:false}]),'[]']);
assert.equal(Number((await scope(prevStart,prevEnd)).spend_minor.groceries),0);
assert.equal(Number((await scope(target,targetEnd)).spend_minor.groceries),50000);
assert.equal((await scope(target,targetEnd,target)).status,'held');
console.log('PASS server-side budget threshold uses future period exactly, requires original source coverage');

// Separate owner: year-boundary education service, one cash outflow plus separate fee.
// Public defaults are synthetic; optional runtime values support private isolated acceptance.
const svcDate=process.env.FINOVA_SYNTHETIC_SERVICE_DATE??'2025-12-24';
const svcMinor=process.env.FINOVA_SYNTHETIC_SERVICE_MINOR??'72461';
const feeMinor=process.env.FINOVA_SYNTHETIC_FEE_MINOR??'37';
assert.match(svcDate,/^\d{4}-12-2[0-7]$/);assert.match(svcMinor,/^[1-9]\d*$/);assert.match(feeMinor,/^[1-9]\d*$/);
const decimal=v=>{const n=BigInt(v);return (n/100n).toString()+'.'+(n%100n).toString().padStart(2,'0')};
const svcYear=Number(svcDate.slice(0,4)),svcStart=svcYear+'-12-28',svcEnd=(svcYear+1)+'-01-27',priorStart=svcYear+'-11-28',priorEnd=svcYear+'-12-27',schoolBank=randomUUID();
await q("insert into accounts values($1,$2,'Checking','SAR',null,2000,'Synthetic school bank',null)",[schoolBank,other]);
await q("insert into categories values($1,'School & Children'),($2,'Miscellaneous')",[randomUUID(),randomUUID()]);
if(productionProfile){
 const policy={items:[{kind:'monthly_living',label:'School & Children'},{kind:'monthly_living',label:'Miscellaneous'}]};
 await q('insert into finova_salary_budget_plan_review values($1,$2,$3::jsonb)',[other,svcYear,JSON.stringify(policy)]);
 await q('insert into finova_salary_budget_plan_activation values($1,$2,md5(($3::jsonb)::text),$4,$5)',[other,svcYear,JSON.stringify(policy),priorStart,svcEnd]);
}
await role(other);
if(productionProfile)await assert.rejects(create(randomUUID(),ref('expense',schoolBank,'1.00','Synthetic invalid plan label',{date:svcDate,category:'Other',budgetCategory:'Not in active plan'})),/Select an explicit active salary budget category/);
const svcReq=ref('expense',schoolBank,decimal(svcMinor),'Synthetic education service',{date:svcDate,category:'Kids School Transportation',budgetCategory:'School & Children'});
const svcIntent=[{cycle_start:svcStart,amount_minor:svcMinor}];
await assert.rejects(createFuture(randomUUID(),{...svcReq,description:'Synthetic reimbursement category',source_reference:'invalid-ref',category:'Education reimbursement'},svcIntent),/dedicated source|reimbursement|eligible/);
const svcKey=randomUUID();const svcResult=await createFuture(svcKey,svcReq,svcIntent);
assert.equal(svcResult.budget_period_attribution.actual_date,svcDate);assert.equal(svcResult.budget_period_attribution.source_category,'School & Children');
assert.equal((await createFuture(svcKey,svcReq,svcIntent)).idempotent,true);
const feeResult=await create(randomUUID(),ref('expense',schoolBank,decimal(feeMinor),'Synthetic separate bank charge',{date:svcDate,category:'Fee',budgetCategory:'Miscellaneous'}));
if(productionProfile){
 const editFee=await change(randomUUID(),feeResult.transaction_id,{action:'edit',reason:'Synthetic category correction',...ref('expense',schoolBank,decimal(feeMinor),'Synthetic separate bank charge',{date:svcDate,category:'Fee',budgetCategory:'Miscellaneous'})});
 assert.equal(editFee.action,'edit');
}
await reset();
assert.equal(await one('select count(*)::int from transactions where user_id=$1',[other]),2);
assert.equal(await one('select count(*)::int from transactions where user_id=$1 and date=$2::date',[other,svcDate]),2);
assert.equal(await one('select balance=(2000-($2::numeric+$3::numeric)/100) from accounts where id=$1',[schoolBank,svcMinor,feeMinor]),true);
assert.equal(await one('select count(*)::int from reimbursement_payment_intents'),0);
const svcScope=async(lo,hi)=>one('select finova_threshold_budget_window($1,$2,$3,$4::jsonb,$5::jsonb)',[other,lo,hi,JSON.stringify([{account_id:schoolBank,status:'complete_source_account_economic_ledger',issuer_start:priorStart,owner_cutoff:hi,classification_open:false}]),'[]']);
const prev=await svcScope(priorStart,priorEnd),next=await svcScope(svcStart,svcEnd);
assert.equal(prev.status,'verified');assert.equal(next.status,'verified');assert.equal(Number(prev.spend_minor['school & children']??0),0);
assert.equal(Number(next.spend_minor['school & children']),Number(svcMinor));
assert.equal(Number(prev.spend_minor.miscellaneous),Number(feeMinor));
assert.equal(Number(next.spend_minor.miscellaneous??0),0);
await role(other);await one("select change_my_budget_period_attribution($1,$2,$3,1,'reverse','[]'::jsonb,'Synthetic linked-source guard',true)",[svcResult.transaction_id,svcDate,svcMinor]);await reset();
await q('insert into reimbursement_payment_intents values($1)',[svcResult.transaction_id]);
await role(other);await assert.rejects(one("select change_my_budget_period_attribution($1,$2,$3,2,'allocate',$4::jsonb,'Synthetic linked-source guard',true)",[svcResult.transaction_id,svcDate,svcMinor,JSON.stringify(svcIntent)]),/separately linked/);
await reset();assert.equal(await one('select count(*)::int from transactions where user_id=$1',[other]),2);
console.log('PASS cross-year education expense, separate bank fee, budget-only attribution and independently linked reimbursement rejection');
console.log('PASS atomic advance payment, exact minor units, rollback, owner role, idempotent retry, split, reversal, no new financial movement');
}catch(e){console.error('TEST FAILURE:',e.message,e.query?.slice(0,300));process.exitCode=1}finally{await db.exec('rollback; reset role').catch(()=>{});await db.close()}
