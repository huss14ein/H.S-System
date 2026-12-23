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
CREATE TABLE public.investment_portfolios(id uuid primary key,user_id uuid,account_id uuid,owner text,currency text default 'USD');
CREATE TABLE public.reconciliation_adjustments(id uuid primary key,user_id uuid,entity_type text,entity_id uuid,mechanism text,status text,reversed_by_adjustment_id uuid,effective_date date,actual_value numeric);
CREATE TABLE public.period_locks(user_id uuid,year_month text);
CREATE TABLE public.transactions(id uuid primary key,user_id uuid,date date,description text,amount numeric,type text,"accountId" uuid,category text,"transferGroupId" uuid,"transferRole" text,note text,status text, "budgetCategory" text,budget_category text,subcategory text, "transactionNature" text,transaction_nature text,"expenseType" text,expense_type text,category_id uuid, transfer_group_id uuid,transfer_role text,"recurringId" uuid,recurring_id uuid,"statementId" uuid,reconciliation_adjustment_id uuid,updated_at timestamptz default now());
CREATE TABLE public.investment_transactions(id uuid primary key,user_id uuid,account_id uuid,portfolio_id uuid,date text,type text,symbol text,quantity numeric,price numeric,total numeric,currency text,linked_cash_account_id uuid,note text,idempotency_key text,reconciliation_adjustment_id uuid,updated_at timestamptz default now(),unique(user_id,idempotency_key));
CREATE TABLE public.holdings(id uuid primary key,user_id uuid,portfolio_id uuid,symbol text,quantity numeric,avg_cost numeric,current_price numeric,current_value numeric,realized_pnl numeric,unrealized_pnl numeric);
CREATE TABLE public.corporate_action_events(id uuid primary key,user_id uuid,portfolio_id uuid,symbol text,linked_symbol text,status text,action_type text);
CREATE TABLE public.investment_cost_lots(id uuid primary key default gen_random_uuid(),user_id uuid,portfolio_id uuid,symbol text,market text,acquisition_date date,quantity_remaining numeric,cost_per_share numeric,book_currency text,source_transaction_id uuid);
CREATE TABLE public.liabilities(id uuid primary key,user_id uuid,account_id uuid,amount numeric);
CREATE TABLE public.budget_shared_transactions(source_transaction_id uuid,contributor_user_id uuid);
CREATE TABLE public.budget_shares(shared_with_user_id uuid,category text);
CREATE FUNCTION public.set_updated_at() returns trigger language plpgsql as $$begin new.updated_at=now();return new;end;$$;
CREATE TRIGGER trg_transactions_updated_at before update on public.transactions for each row execute function public.set_updated_at();
INSERT INTO auth.users VALUES('${u}'),('${v}');
INSERT INTO public.users VALUES('${u}','Admin',true,false),('${v}','Restricted',true,false);
INSERT INTO public.accounts VALUES('${bank}','${u}','Checking',730.41,'SAR',null),('${card}','${u}','Credit',-126.82,'SAR',null),('${invest}','${u}','Investment',196.17,'SAR',null),('${other}','${v}','Checking',12.34,'SAR',null);
INSERT INTO public.investment_portfolios(id,user_id,account_id,owner) VALUES('${pf}','${u}','${invest}',null);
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

await db.exec(readFileSync('./supabase/migrations/20261222204500_verified_execution_order.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261222204700_verified_trade_history_repair.sql','utf8'));
await db.exec("alter table public.accounts add column linked_account_ids jsonb; update accounts set linked_account_ids=jsonb_build_array('"+bank+"') where id='"+invest+"';");
await db.exec(readFileSync('./supabase/migrations/20261223084500_preserve_verified_trade_attribution.sql','utf8'));
const hold='a1111111-1111-1111-1111-111111111111',buy='a2222222-2222-2222-2222-222222222222',dup='a3333333-3333-3333-3333-333333333333',sell='a4444444-4444-4444-4444-444444444444',repair='a5555555-5555-5555-5555-555555555555';
await db.query("insert into holdings values($1,$2,$3,'TEST',1,30,45,45,4,null)",[hold,u,pf]);
for(const [id,type,price] of [[buy,'buy',10],[dup,'buy',10],[sell,'sell',14]]) await db.query("insert into investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency) values($1,$2,$3,$4,'2025-03-10',$5,'TEST',1,$6,$6,'USD')",[id,u,invest,pf,type,price]);
await db.query("update investment_transactions set linked_cash_account_id=$1,price=10.0001,total=10.0001 where id=$2",[bank,buy]);
await db.query("update investment_transactions set linked_cash_account_id=$1 where id=$2",[invest,sell]);
const bankTx='f1111111-1111-1111-1111-111111111111';
await db.query(`insert into transactions(id,user_id,date,description,amount,type,"accountId") values($1,$2,'2025-03-10','independent bank posting',-37.5,'expense',$3)`,[bankTx,u,bank]);
const cashSnapshot=async()=>JSON.stringify((await db.query("select (select jsonb_agg(to_jsonb(x) order by id) from accounts x) accounts,(select jsonb_agg(to_jsonb(x) order by id) from transactions x) bank")).rows[0]);
const originalCash=await cashSnapshot();
const extra='a6666666-6666-6666-6666-666666666666';
const events=[
{id:buy,trade_date:'2025-03-10',trade_time:'09:10:00',rank:0,type:'buy',quantity:1,price:10,source_hash:'a'.repeat(64),cash_sar:37.5},
{id:extra,trade_date:'2025-03-10',trade_time:'09:20:00',rank:1,type:'buy',quantity:1,price:20,source_hash:'b'.repeat(64),cash_sar:75},
{id:sell,trade_date:'2025-03-10',trade_time:'10:00:00',rank:2,type:'sell',quantity:1,price:14,source_hash:'c'.repeat(64),cash_sar:52.5}];
await db.exec(`SET app.uid='${u}'`);
const preview=async(p=events)=>(await db.query('select public.preview_verified_usd_trade_history($1::jsonb) result',[JSON.stringify(p)])).rows[0].result;
const previewResult=await preview();assert.equal(Number(previewResult.quantity),1);assert.equal(Number(previewResult.average),15);assert.equal(Number(previewResult.fifo_realized),4);assert.equal(Number(previewResult.lots[0].price),20);
await assert.rejects(preview([{...events[0],type:'sell'},...events.slice(1)]),/sale exceeds/);
await assert.rejects(preview([{...events[0],cash_sar:39},...events.slice(1)]),/ambiguous source/);
const versions=(await db.query("select jsonb_object_agg(id::text,updated_at) versions from investment_transactions where symbol='TEST'")).rows[0].versions;
const apply=async(delta=-9.9999,p=events,before=versions)=>(await db.query('select public.apply_verified_trade_history_repair($1,$2,$3,$4,$5,$6,$7::jsonb,$8::jsonb,$9,$10,$11,$12,$13) result',[repair,invest,pf,'TEST',iAnchor,196.17,JSON.stringify(before),JSON.stringify(p),1,30,1,15,delta])).rows[0].result;
await assert.rejects(apply(-11),/delta mismatch/);
assert.equal(Number((await db.query("select count(*) n from investment_transactions where symbol='TEST'")).rows[0].n),3);
await assert.rejects(apply(-9.9999,events,{}),/history changed/);
await db.exec('SET ROLE authenticated');await assert.rejects(apply(),/permission denied/);await db.exec('RESET ROLE');
const plan=(p=events)=>({p_id:repair,p_account:invest,p_portfolio:pf,p_symbol:'TEST',p_anchor:iAnchor,p_balance:196.17,p_before:versions,p_events:p,p_old_quantity:1,p_old_average:30,p_expected_quantity:1,p_expected_average:15,p_expected_cash_delta_usd:-9.9999});
const batch=async(p=events)=>(await db.query('select public.apply_verified_trade_history_batch($1::jsonb) result',[JSON.stringify([plan(p)])])).rows[0].result;
await db.exec('SET ROLE authenticated');
await assert.rejects(batch(events.slice(1)),/one-to-one/);
await assert.rejects(batch([...events,{...events[0],id:dup,trade_time:'11:00:00',rank:3,source_hash:'d'.repeat(64)}]),/one-to-one/);
await assert.rejects(batch([{...events[0],quantity:2},...events.slice(1)]),/one-to-one/);
await assert.rejects(batch([{...events[0],price:10.01},...events.slice(1)]),/one-to-one/);
await assert.rejects(batch([...events.slice(0,2),{...events[2],price:14.0001}]),/one-to-one/);
await db.exec('RESET ROLE');
await db.query("update accounts set linked_account_ids='[]'::jsonb where id=$1",[invest]);
await assert.rejects(batch(),/one-to-one/);
await db.query('update accounts set linked_account_ids=jsonb_build_array($1::text) where id=$2',[bank,invest]);
await db.query('update accounts set user_id=$1 where id=$2',[v,bank]);
await assert.rejects(batch(),/one-to-one/);
await db.query('update accounts set user_id=$1 where id=$2',[u,bank]);
assert.equal(await cashSnapshot(),originalCash);
await db.exec('SET ROLE authenticated');const result=await batch();await db.exec('RESET ROLE');const a=result.results[0].outcome;
assert.equal((await db.query('select linked_cash_account_id from investment_transactions where id=$1',[buy])).rows[0].linked_cash_account_id,bank);
assert.equal((await db.query('select linked_cash_account_id from investment_transactions where id=$1',[sell])).rows[0].linked_cash_account_id,invest);
assert.equal((await db.query('select linked_cash_account_id from investment_transactions where id=$1',[extra])).rows[0].linked_cash_account_id,null);
assert.equal(await cashSnapshot(),originalCash);
assert(a.ok);assert.equal(a.cash_delta,0);assert.equal(Number(a.basis_usd),9.9999);assert.equal(Number((await db.query("select balance from accounts where id=$1",[invest])).rows[0].balance),196.17);
assert.equal(Number((await db.query("select avg_cost from holdings where id=$1",[hold])).rows[0].avg_cost),15);
assert.equal(Number((await db.query("select quantity_remaining from investment_cost_lots where symbol='TEST'")).rows[0].quantity_remaining),1);
assert.equal(Number((await db.query("select cost_per_share from investment_cost_lots where symbol='TEST'")).rows[0].cost_per_share),20);
assert.equal(Number((await db.query("select count(*) n from investment_transactions where id=$1",[dup])).rows[0].n),0);
assert.equal(Number((await db.query("select jsonb_array_length(before_trades) n from verified_trade_history_repairs")).rows[0].n),3);
await assert.rejects(apply(),/Active historical symbol repair/);
await assert.rejects(db.query("update investment_transactions set price=99 where id=$1",[buy]),/Reverse the complete verified trade repair/);

await db.query('update accounts set user_id=$1 where id=$2',[v,bank]);
await assert.rejects(db.query('select public.reverse_verified_trade_history_repair($1)',[repair]),/no longer in owner scope/);
await db.query('update accounts set user_id=$1 where id=$2',[u,bank]);
const undo=(await db.query('select public.reverse_verified_trade_history_repair($1) result',[repair])).rows[0].result;
assert(undo.ok);assert.equal(Number((await db.query("select avg_cost from holdings where id=$1",[hold])).rows[0].avg_cost),30);
assert.equal(Number((await db.query("select count(*) n from investment_transactions where id=$1",[dup])).rows[0].n),1);
assert.equal(Number((await db.query("select balance from accounts where id=$1",[invest])).rows[0].balance),196.17);
assert.equal(await cashSnapshot(),originalCash);
assert.equal((await db.query('select linked_cash_account_id from investment_transactions where id=$1',[buy])).rows[0].linked_cash_account_id,bank);
assert.equal((await db.query('select linked_cash_account_id from investment_transactions where id=$1',[sell])).rows[0].linked_cash_account_id,invest);
await db.close();console.log('PASS: isolated verified symbol replay; exact WAC, FIFO, duplicate archive, cash and capital invariants; no client write permission.');
