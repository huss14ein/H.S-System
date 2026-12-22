import {PGlite} from '@electric-sql/pglite';
import {readFileSync} from 'node:fs';
import assert from 'node:assert/strict';
const db=new PGlite();
const u='11111111-1111-1111-1111-111111111111',v='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
const bank='22222222-2222-2222-2222-222222222222', card='33333333-3333-3333-3333-333333333333',invest='44444444-4444-4444-4444-444444444444',other='bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb';
const bAnchor='55555555-5555-5555-5555-555555555555',cAnchor='66666666-6666-6666-6666-666666666666',iAnchor='77777777-7777-7777-7777-777777777777';
const pf='88888888-8888-8888-8888-888888888888',p1='99999999-9999-9999-9999-999999999999',p2='cccccccc-cccc-cccc-cccc-cccccccccccc';
await db.exec(`
CREATE ROLE anon;CREATE ROLE authenticated;
CREATE SCHEMA auth;CREATE TABLE auth.users(id uuid PRIMARY KEY);
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql AS $$select nullif(current_setting('app.uid',true),'')::uuid$$;
GRANT USAGE ON SCHEMA auth TO authenticated,anon;GRANT EXECUTE ON FUNCTION auth.uid() TO authenticated,anon;
CREATE TABLE public.users(id uuid primary key,role text,approved boolean,signup_rejected boolean);
CREATE TABLE public.accounts(id uuid primary key,user_id uuid,type text,balance numeric,currency text,owner text);
CREATE TABLE public.investment_portfolios(id uuid primary key,user_id uuid,account_id uuid,owner text);
CREATE TABLE public.reconciliation_adjustments(id uuid primary key,user_id uuid,entity_type text,entity_id uuid,mechanism text,status text,reversed_by_adjustment_id uuid,effective_date date,actual_value numeric);
CREATE TABLE public.period_locks(user_id uuid,year_month text);
CREATE TABLE public.transactions(id uuid primary key,user_id uuid,date date,description text,amount numeric,type text,"accountId" uuid,category text,"transferGroupId" uuid,"transferRole" text,note text,status text, "budgetCategory" text,budget_category text,subcategory text, "transactionNature" text,transaction_nature text,"expenseType" text,expense_type text,category_id uuid, transfer_group_id uuid,transfer_role text,"recurringId" uuid,recurring_id uuid,"statementId" uuid,reconciliation_adjustment_id uuid,updated_at timestamptz default now());
CREATE TABLE public.investment_transactions(id uuid primary key,user_id uuid,account_id uuid,portfolio_id uuid,date text,type text,symbol text,quantity numeric,price numeric,total numeric,currency text,linked_cash_account_id uuid,note text,idempotency_key text,reconciliation_adjustment_id uuid,updated_at timestamptz default now(),unique(user_id,idempotency_key));
CREATE TABLE public.liabilities(id uuid primary key,user_id uuid,account_id uuid,amount numeric);
CREATE TABLE public.budget_shared_transactions(source_transaction_id uuid,contributor_user_id uuid);
CREATE TABLE public.budget_shares(shared_with_user_id uuid,category text);
CREATE FUNCTION public.set_updated_at() returns trigger language plpgsql as $$begin new.updated_at=now();return new;end;$$;
CREATE TRIGGER trg_transactions_updated_at before update on public.transactions for each row execute function public.set_updated_at();
INSERT INTO auth.users VALUES('${u}'),('${v}');
INSERT INTO public.users VALUES('${u}','Admin',true,false),('${v}','Restricted',true,false);
INSERT INTO public.accounts VALUES('${bank}','${u}','Checking',730.41,'SAR',null),('${card}','${u}','Credit',-126.82,'SAR',null),('${invest}','${u}','Investment',196.17,'SAR',null),('${other}','${v}','Checking',12.34,'SAR',null);
INSERT INTO public.investment_portfolios VALUES('${pf}','${u}','${invest}',null);
INSERT INTO public.reconciliation_adjustments VALUES
 ('${bAnchor}','${u}','account','${bank}','reconcile_balance','applied',null,(timezone('Asia/Riyadh',now()))::date,730.41),
 ('${cAnchor}','${u}','account','${card}','reconcile_balance','applied',null,(timezone('Asia/Riyadh',now()))::date,-126.82),
 ('${iAnchor}','${u}','account','${invest}','reconcile_balance','applied',null,(timezone('Asia/Riyadh',now()))::date,196.17);
INSERT INTO public.liabilities VALUES(gen_random_uuid(),'${u}','${card}',126.82);
GRANT SELECT ON public.users TO authenticated; ALTER TABLE public.users ENABLE ROW LEVEL SECURITY;
CREATE POLICY own_users ON public.users FOR SELECT TO authenticated USING(id=auth.uid());
`);
for(const table of ['accounts','investment_portfolios','reconciliation_adjustments','period_locks','transactions','investment_transactions','liabilities']){
 await db.exec(`ALTER TABLE public.${table} ENABLE ROW LEVEL SECURITY; CREATE POLICY own ON public.${table} FOR ALL TO authenticated USING(user_id=auth.uid()) WITH CHECK(user_id=auth.uid());GRANT SELECT,INSERT,UPDATE,DELETE ON public.${table} TO authenticated;`);
}
await db.exec(readFileSync('./supabase/migrations/20261222175351_historical_dividend_restoration.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261222181826_historical_transfer_restoration.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261222190600_repair_existing_historical_investment_debit.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261222195900_reclassify_false_historical_transfer.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261222200700_atomic_historical_capital_bundle.sql','utf8'));
await db.exec(`SET ROLE authenticated; SET app.uid='${u}'`);

const snb='16161616-1616-1616-1616-161616161616',sAnchor='17171717-1717-1717-1717-171717171717';
const legacy='dddddddd-dddd-dddd-dddd-dddddddddddd',repairId='eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee';
const fi='12121212-1212-1212-1212-121212121212',fb='13131313-1313-1313-1313-131313131313',fa='14141414-1414-1414-1414-141414141414',fg='15151515-1515-1515-1515-151515151515',missing='18181818-1818-1818-1818-181818181818',bundle='19191919-1919-1919-1919-191919191919';
await db.query("insert into accounts(id,user_id,type,balance,currency,owner) values($1,$2,'Checking',0,'SAR',null)",[snb,u]);
await db.query("insert into reconciliation_adjustments(id,user_id,entity_type,entity_id,mechanism,status,reversed_by_adjustment_id,effective_date,actual_value) values($1,$2,'account',$3,'reconcile_balance','noop',null,(timezone('Asia/Riyadh',now()))::date,0)",[sAnchor,u,snb]);
const er=(await db.query("insert into transactions(id,user_id,date,description,amount,type,\"accountId\",category,status,\"budgetCategory\") values($1,$2,'2025-06-13','Legacy investment contribution',-41.57,'expense',$3,'Savings & Investments','Approved','Savings & Investments') returning to_jsonb(transactions) snapshot",[legacy,u,bank])).rows[0].snapshot;
const vi=(await db.query("insert into investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency) values($1,$2,$3,$4,'2025-09-15','withdrawal','CASH',0,0,27.89,'SAR') returning to_jsonb(investment_transactions) snapshot",[fi,u,invest,pf])).rows[0].snapshot;
const bt=(await db.query("insert into transactions(id,user_id,date,description,amount,type,\"accountId\",category,status,\"transferGroupId\",\"transferRole\") values($1,$2,'2025-09-15','Legacy false receipt',27.89,'income',$3,'Transfer','Approved',$4,'principal_in') returning to_jsonb(transactions) snapshot",[fb,u,bank,fg])).rows[0].snapshot;
const e={p_id:repairId,p_debit_account:bank,p_credit_account:invest,p_debit_anchor:bAnchor,p_credit_anchor:iAnchor,p_debit_balance:730.41,p_credit_balance:196.17,p_debit_date:'2025-06-10',p_credit_date:'2025-06-10',p_debit_source_hash:'e'.repeat(64),p_credit_source_hash:'f'.repeat(64),p_currency:'SAR',p_amount:41.57,p_investment_portfolio:pf,p_existing_debit_id:legacy,p_existing_updated_at:er.updated_at};
const external=process.argv.includes('--external');
const m={p_id:missing,p_debit_account:snb,p_credit_account:invest,p_debit_anchor:sAnchor,p_credit_anchor:iAnchor,p_debit_balance:0,p_credit_balance:196.17,p_debit_date:'2025-08-12',p_credit_date:'2025-08-12',p_debit_source_hash:'1'.repeat(64),p_credit_source_hash:'2'.repeat(64),p_currency:'SAR',p_amount:11.22,p_investment_portfolio:pf};
if(external)Object.assign(m,{p_debit_account:null,p_debit_anchor:null,p_debit_balance:null,p_external_source_kind:'external_personal_funds'});
const f={p_id:fa,p_investment_id:invest,p_bank_id:bank,p_portfolio_id:pf,p_investment_anchor:iAnchor,p_bank_anchor:bAnchor,p_investment_balance:196.17,p_bank_balance:730.41,p_investment_row:fi,p_bank_row:fb,p_investment_updated_at:vi.updated_at,p_bank_updated_at:bt.updated_at,p_original_date:'2025-09-15',p_amount:27.89,p_currency:'SAR',p_broker_hash:'7'.repeat(64),p_bank_hash:'8'.repeat(64),p_reason:'Independent statements prove this is a balance correction only.'};
const balances=async()=> (await db.query('select id,balance from accounts order by id')).rows.map(r=>[r.id,Number(r.balance)]);
const old=await balances();
const capital=async()=>Number((await db.query("select public.verified_bundle_capital($1,'SAR') cap",[invest])).rows[0].cap);
const count=async(t)=>Number((await db.query('select count(*) n from '+t)).rows[0].n);
const apply=async(ee=e,mm=m,ff=f,before=-27.89,after=52.79)=>(await db.query('select public.apply_historical_capital_bundle($1,$2,$3,$4::jsonb,$5::jsonb,$6::jsonb) AS r',[bundle,before,after,JSON.stringify(ee),JSON.stringify(mm),JSON.stringify(ff)])).rows[0].r;
const reverse=async()=>(await db.query('select public.reverse_historical_capital_bundle($1) AS r',[bundle])).rows[0].r;
assert.equal(await capital(),-27.89);
await assert.rejects(apply(e,m,f,-27.89,52.78),/complete difference/);
await assert.rejects(apply(e,m,{...f,p_bank_updated_at:'2000-01-01T00:00:00Z'}),/changed or outside/);
assert.equal(await count('historical_transfer_restorations'),0);assert.equal(await count('historical_false_transfer_reclassifications'),0);assert.equal(await count('historical_capital_correction_bundles'),0);
assert.equal(await count('transactions'),2);assert.equal(await count('investment_transactions'),1);assert.equal(await capital(),-27.89);assert.deepEqual(await balances(),old);
if(external){
 await assert.rejects(apply(e,{...m,p_debit_account:snb},f),/complete difference/);
 await assert.rejects(apply(e,{...m,p_external_source_kind:'unverified'},f),/Invalid independently verified/);
 assert.equal(await count('historical_external_contributions'),0);
 assert.deepEqual(await balances(),old);
}
const result=await apply();assert.equal(Number(result.after_capital),52.79);assert.equal(result.cash_delta,0);assert.equal(await capital(),52.79);assert.deepEqual(await balances(),old);
assert.equal(await count('historical_capital_correction_bundles'),1);assert.equal(await count('historical_transfer_restorations'),external?1:2);assert.equal(await count('historical_external_contributions'),external?1:0);assert.equal(await count('historical_false_transfer_reclassifications'),1);
assert.equal((await apply()).already_applied,true);
if(external){
 const legs=(await db.query('select type,linked_cash_account_id,note,total from investment_transactions where historical_external_contribution_id=$1 order by type',[missing])).rows;
 assert.equal(legs.length,2);assert.equal(legs[0].type,'deposit');assert.equal(legs[1].type,'withdrawal');assert(legs.every(x=>x.linked_cash_account_id===null&&Number(x.total)===11.22));
 await assert.rejects(db.query('select public.reverse_external_contribution($1)',[missing]),/permission denied/);
 await assert.rejects(db.query('update investment_transactions set total=99 where historical_external_contribution_id=$1',[missing]),/Reverse the complete external contribution/);
 assert.equal(await count('accounts'),old.length);
}
await assert.rejects(db.query('select public.reverse_historical_transfer($1)',[repairId]),/complete capital correction bundle/);
await assert.rejects(db.query('select public.reverse_false_historical_transfer($1)',[fa]),/complete capital correction bundle/);
await db.query('insert into period_locks values($1,$2)',[u,'2025-06']);
await assert.rejects(reverse(),/locked/i);assert.equal(await capital(),52.79);assert.deepEqual(await balances(),old);
await db.query('delete from period_locks where user_id=$1',[u]);
assert.equal((await reverse()).cash_delta,0);assert.equal(await capital(),-27.89);assert.deepEqual(await balances(),old);
assert.equal(await count('transactions'),2);assert.equal(await count('investment_transactions'),1);assert.equal((await reverse()).already_reversed,true);
await assert.rejects(apply(),/Conflicting capital bundle retry/);
await db.exec("RESET ROLE; SET ROLE anon");await assert.rejects(apply(),/permission denied/);
await db.close();console.log('PASS: complete capital difference applied atomically, late failure rolls back all three operations, and only whole-bundle reversal is allowed.');

