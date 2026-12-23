import {PGlite} from '@electric-sql/pglite';
import {readFileSync} from 'node:fs';
import assert from 'node:assert/strict';
import {buildExactVerifiedRealizedProjection} from '../services/exactVerifiedRealizedProjection.ts';
const db=new PGlite();
const u='11111111-1111-1111-1111-111111111111',v='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
const bank='22222222-2222-2222-2222-222222222222', card='33333333-3333-3333-3333-333333333333',invest='e4444444-4444-4444-4444-444444444444',other='bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb';
const bAnchor='55555555-5555-5555-5555-555555555555',cAnchor='66666666-6666-6666-6666-666666666666',iAnchor='e7777777-7777-7777-7777-777777777777';
const pf='e8888888-8888-8888-8888-888888888888',p1='99999999-9999-9999-9999-999999999999',p2='cccccccc-cccc-cccc-cccc-cccccccccccc';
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
await db.exec(readFileSync('./supabase/migrations/20261223151000_exact_execution_evidence_writer.sql','utf8'));
await db.exec("alter table public.corporate_action_events add column execution_date date,add column ratio_numerator numeric,add column ratio_denominator numeric;");
for(const table of ["holdings","corporate_action_events","investment_cost_lots"]) await db.exec("ALTER TABLE public."+table+" ENABLE ROW LEVEL SECURITY; CREATE POLICY owned_exact_read ON public."+table+" FOR SELECT TO authenticated USING(user_id=auth.uid()); GRANT SELECT ON public."+table+" TO authenticated;");
await db.exec('alter table public.investment_cost_lots add column source_corporate_action_id uuid');
await db.exec('create table public.broker_statement_snapshots(id uuid primary key,user_id uuid,account_id uuid,portfolio_id uuid,as_of_date date,capital numeric,cash numeric,market_value numeric)');
await db.query("insert into public.broker_statement_snapshots values(gen_random_uuid(),$1,$2,$3,'2025-01-05',999.99,196.17,815.551)",[u,invest,pf]);
await db.exec(readFileSync('./supabase/migrations/20261223152000_exact_closed_monetary_correction.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261223161000_exact_equivalent_group_source_evidence.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261223161100_exact_native_sar_source_evidence.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261223161201_exact_group_native_settlement_reader.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261223161204_verified_native_nontrade_evidence.sql','utf8'));
 await db.exec(readFileSync('./supabase/migrations/20261223161231_exact_group_singleton_date_correction.sql','utf8'));
 await db.exec(readFileSync('./supabase/migrations/20261223161232_exact_open_group_singleton_monetary_preview.sql','utf8'));
 await db.exec(readFileSync('./supabase/migrations/20261223161234_exact_open_group_singleton_monetary_write.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261223161236_exact_split_source_evidence.sql','utf8'));

await db.exec(readFileSync('./supabase/migrations/20261223161237_exact_corporate_cash_source_evidence.sql','utf8'));
const id=n=>'10000000-0000-0000-0000-'+String(n).padStart(12,'0');
for(const [i,dt,ty,q,px,tot] of [[1,'2025-01-01','buy','12','5.1','61.2'],[2,'2025-01-03','sell','7','6','42'],[3,'2025-05-05','sell','5','4','20']]){
 await db.query("insert into investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency) values($1,$2,$3,$4,$5,$6,'SYNTH',$7,$8,$9,'USD')",[id(i),u,invest,pf,dt,ty,q,px,tot]);}
await db.query("insert into holdings values($1,$2,$3,'SYNTH',0,0,0,0,999,null)",[id(4),u,pf]);
const versions=(await db.query("select jsonb_object_agg(id::text,updated_at) v from investment_transactions where symbol='SYNTH'")).rows[0].v;
const events=[
{source_hash:'a'.repeat(64),sequence:2,source_date:'2025-01-01',source_time:'13:00:00',kind:'buy',signed_sar:'-229.50001',opening_sar:'500.00000',closing_sar:'270.49999',quantity:'12',price_usd:'5.1',legacy_id:id(1)},
{source_hash:'b'.repeat(64),sequence:4,source_date:'2025-01-03',source_time:'13:00:00',kind:'sell',signed_sar:'157.50000',opening_sar:'100.00000',closing_sar:'257.50000',quantity:'7',price_usd:'6',legacy_id:id(2)},
{source_hash:'c'.repeat(64),sequence:5,source_date:'2025-01-04',source_time:'13:00:00',kind:'corporate_reversal_cash',signed_sar:'-95.12345',opening_sar:'257.50000',closing_sar:'162.37655'}];
const today=(await db.query("select timezone('Asia/Riyadh',now())::date::text d")).rows[0].d;
const plan={id:id(9),account_id:invest,portfolio_id:pf,anchor_id:iAnchor,symbol:'SYNTH',expected_cash:'196.17',owner_zero_confirmed_date:today,owner_confirmation_hash:'d'.repeat(64),statement_hash:'e'.repeat(64),completeness:'reviewed_all_statement_symbol_labelled_cash',expected_versions:versions,events,unmatched_legacy_ids:[id(3)]};
const snap=async()=>JSON.stringify((await db.query("select (select jsonb_agg(to_jsonb(x) order by id) from accounts x) a,(select jsonb_agg(to_jsonb(x) order by id) from investment_transactions x) t,(select jsonb_agg(to_jsonb(x) order by id) from holdings x) h,(select jsonb_agg(to_jsonb(x) order by id) from investment_cost_lots x) l,(select jsonb_agg(to_jsonb(x) order by id) from corporate_action_events x) c")).rows[0]);
// Independent symbol attempts to reuse an already-attributed source hash.
const dupBuy=id(40),dupSell=id(41);
await db.query("insert into holdings values($1,$2,$3,'DUPSYM',0,0,0,0,0,null)",[id(42),u,pf]);
await db.query("insert into investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency) values($1,$2,$3,$4,'2025-01-01','buy','DUPSYM',1,2,2,'USD'),($5,$2,$3,$4,'2025-01-03','sell','DUPSYM',1,2,2,'USD')",[dupBuy,u,invest,pf,dupSell]);
const dupVersions=(await db.query("select jsonb_object_agg(id::text,updated_at) v from investment_transactions where symbol='DUPSYM'")).rows[0].v;
const dupPlan={id:id(43),symbol:'DUPSYM',account_id:invest,portfolio_id:pf,anchor_id:iAnchor,expected_cash:'196.17',expected_versions:dupVersions,reference_fx:'3.75',statement_evidence_hash:'f'.repeat(64),prior_audit_id:null,events:[{id:dupBuy,trade_date:'2025-01-01',trade_time:'09:00:00',rank:0,type:'buy',quantity:'1',price:'2',cash_sar:'7.5',source_hash:events[0].source_hash},{id:dupSell,trade_date:'2025-01-03',trade_time:'09:00:00',rank:0,type:'sell',quantity:'1',price:'2',cash_sar:'7.5',source_hash:'9'.repeat(64)}]};
const original=await snap();await db.exec("set app.uid='"+u+"';set role authenticated");
const preview=async(p)=> (await db.query('select public.preview_exact_corporate_cash_source($1::jsonb) r',[JSON.stringify(p)])).rows[0].r;
const commit=async(p)=>(await db.query('select public.commit_exact_corporate_cash_source($1::jsonb) r',[JSON.stringify(p)])).rows[0].r;
const list=async()=>(await db.query('select public.list_exact_corporate_cash_source() r')).rows[0].r;
await assert.rejects(preview({...plan,events:[...events.slice(0,2),{...events[2],quantity:'5'}]}),/cash only/);
await assert.rejects(preview({...plan,events:[...events.slice(0,2),{...events[2],closing_sar:'162.37654'}]}),/cash continuity/);
await assert.rejects(preview({...plan,unmatched_legacy_ids:[]}),/Unmatched historical rows/);
const p=await preview(plan);assert.equal(p.source_net_cash_sar,'-167.12346');assert.equal(p.fifo,'unavailable');assert.equal(p.roi,'unavailable');assert.equal(p.unmatched_legacy_count,1);assert.equal((await list()).length,0);
assert.equal((await commit(plan)).source_net_cash_sar,p.source_net_cash_sar);assert.equal((await commit(plan)).already_recorded,true);assert.equal((await list())[0].fresh,true);await assert.rejects(db.query('select public.commit_exact_execution_evidence_batch($1::jsonb)',[JSON.stringify([dupPlan])]),/Active corporate cash source hash/);assert.equal(Number((await db.query('select count(*) n from exact_execution_evidence_commits')).rows[0].n),0);
await db.exec("reset role");assert.equal(await snap(),original);
await db.exec("set app.uid='"+v+"';set role authenticated");await assert.rejects(commit(plan),/Approved Admin/);assert.equal((await list()).length,0);
await db.exec("reset role;set app.uid='"+u+"'");await db.query("update holdings set quantity=1 where symbol='SYNTH'");await db.exec('set role authenticated');assert.equal((await list())[0].fresh,false);await assert.rejects(commit(plan),/Current zero holding/);
const revoked=(await db.query('select public.revoke_exact_corporate_cash_source($1,$2) r',[plan.id,'Reviewed source correction'])).rows[0].r;assert.equal(revoked,true);assert.equal((await list())[0].revoked,true);
await db.close();console.log('PASS source-only cash chronology, exact signed decimal subtotal, no inferred reversal quantity, unmatched legacy rows, zero anchor, immutable evidence, no financial writes, stale and restricted');
