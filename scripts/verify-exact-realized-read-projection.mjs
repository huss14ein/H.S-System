import {PGlite} from '@electric-sql/pglite';
import {readFileSync} from 'node:fs';
import assert from 'node:assert/strict';
import {buildExactVerifiedRealizedProjection} from '../services/exactVerifiedRealizedProjection.ts';
const db=new PGlite();
const u='11111111-1111-1111-1111-111111111111',v='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
const bank='22222222-2222-2222-2222-222222222222', card='33333333-3333-3333-3333-333333333333',invest='d4444444-4444-4444-4444-444444444444',other='bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb';
const bAnchor='55555555-5555-5555-5555-555555555555',cAnchor='66666666-6666-6666-6666-666666666666',iAnchor='d7777777-7777-7777-7777-777777777777';
const pf='d8888888-8888-8888-8888-888888888888',p1='99999999-9999-9999-9999-999999999999',p2='cccccccc-cccc-cccc-cccc-cccccccccccc';
await db.exec(`
CREATE ROLE anon;CREATE ROLE authenticated;CREATE ROLE service_role;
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

await db.exec(readFileSync('./supabase/migrations/20261223150000_exact_verified_realized_read_projection.sql','utf8'));
for(const table of ['holdings','corporate_action_events']) await db.exec("ALTER TABLE public."+table+" ENABLE ROW LEVEL SECURITY; CREATE POLICY owned_exact_read ON public."+table+" FOR SELECT TO authenticated USING(user_id=auth.uid()); GRANT SELECT ON public."+table+" TO authenticated;");
const hold='a1111111-1111-1111-1111-111111111111',buy='a2222222-2222-2222-2222-222222222222',sell='a4444444-4444-4444-4444-444444444444',repair='a5555555-5555-5555-5555-555555555555',unknown='a6666666-6666-6666-6666-666666666666';
await db.query("insert into holdings values($1,$2,$3,'FIXTURE',1,51.235,50,50,-11.24,null)",[hold,u,pf]);
await db.query("insert into holdings values($1,$2,$3,'UNKNOWN',1,2,2,2,0,null)",[unknown,u,pf]);
await db.query("insert into investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency) values($1,$2,$3,$4,'2025-03-10','buy','FIXTURE',2,51.235,102.47,'USD'),($5,$2,$3,$4,'2025-03-10','sell','FIXTURE',1,40,40,'USD')",[buy,u,invest,pf,sell]);
const events=[
 {id:buy,trade_date:'2025-03-10',trade_time:'09:10:00',rank:0,type:'buy',quantity:'2',price:'51.235',source_hash:'a'.repeat(64),cash_sar:'384.2625'},
 {id:sell,trade_date:'2025-03-10',trade_time:'10:00:00',rank:1,type:'sell',quantity:'1',price:'40',source_hash:'b'.repeat(64),cash_sar:'150.000001'}
];
const versions=(await db.query("select jsonb_object_agg(id::text,updated_at) versions from investment_transactions where symbol='FIXTURE'")).rows[0].versions;
await db.exec("set role authenticated;set app.uid='"+u+"'");
const plan={p_id:repair,p_account:invest,p_portfolio:pf,p_symbol:'FIXTURE',p_anchor:iAnchor,p_balance:196.17,p_before:versions,p_events:events,p_old_quantity:1,p_old_average:51.235,p_expected_quantity:1,p_expected_average:51.235,p_expected_cash_delta_usd:0};
const apply=(await db.query("select public.apply_verified_trade_history_batch($1::jsonb) r",[JSON.stringify([plan])])).rows[0].r;
assert.equal(apply.ok,true);assert.equal(Number(apply.cash_delta),0);
const snapshot=async()=>JSON.stringify((await db.query("select (select jsonb_agg(to_jsonb(x) order by id) from accounts x) accounts,(select jsonb_agg(to_jsonb(x) order by id) from investment_transactions x) ledger,(select jsonb_agg(to_jsonb(x) order by id) from holdings x) holdings")).rows[0]);
const original=await snapshot();
const capture=async()=>(await db.query("select public.read_exact_verified_realized_scope($1) s",[pf])).rows[0].s;
const data=await capture();
assert.equal(data.referenceFxKind,'finova_reference_not_execution_fx');
const symbol=data.symbols.find(s=>s.symbol==='FIXTURE');
assert.equal(symbol.fifoRealizedExactUsd,'-11.235');assert.equal(typeof symbol.executionRows[0].quantity,'string');assert.equal(typeof symbol.executionRows[1].sourceReportedCashSar,'string');
const r=buildExactVerifiedRealizedProjection(data);
assert.equal(r.completeGrossScope,false);assert.equal(r.verifiedCount,1);assert.equal(r.totalSymbols,2);
assert.equal(r.verifiedGrossSubtotalDisplayUsd,'-11.24');
assert.deepEqual(r.verifiedGrossSubtotalUsd,{numerator:'-2247',denominator:'200'});
assert.deepEqual(r.verifiedUnclassifiedDifferenceSar,{numerator:'1',denominator:'1000000'});
assert.equal(r.netRealized,'unavailable');assert.equal(await snapshot(),original,'read only projection changed no cash, capital, ledger or holding');
await db.exec("reset role;set role authenticated;set app.uid='"+v+"'");
await assert.rejects(capture(),/Owned personal USD portfolio required/);
await db.exec("reset role;set role anon");
await assert.rejects(capture(),/permission denied/);
await db.exec("reset role;set role service_role");
await assert.rejects(capture(),/permission denied/);
await db.exec("reset role;set app.uid='"+u+"'");
await db.query("update investment_portfolios set owner='Managed' where id=$1",[pf]);
await db.exec("set role authenticated");await assert.rejects(capture(),/Owned personal USD portfolio required/);
await db.exec("reset role");await db.query("update investment_portfolios set owner=null where id=$1",[pf]);
await db.query("update holdings set quantity=2 where id=$1",[hold]);
await db.exec("set role authenticated");
assert.equal(buildExactVerifiedRealizedProjection(await capture()).verifiedCount,0);
await db.exec("reset role");await db.query("update holdings set quantity=1 where id=$1",[hold]);
await db.query("insert into investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency) values(gen_random_uuid(),$1,$2,$3,'2025-03-11','buy','FIXTURE',1,30,30,'USD')",[u,invest,pf]);
await db.exec("set role authenticated");
assert.equal(buildExactVerifiedRealizedProjection(await capture()).verifiedCount,0);
console.log('PASS real migration stack: exact audited decimal strings, source difference separate, no mutation, partial/unknown scope, stale quantity and later transactions fail closed, wrong owner denied.');
await db.close();
