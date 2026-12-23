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
await db.exec(readFileSync('./supabase/migrations/20261223161802_exact_singleton_in_app_prepare.sql','utf8'));
await db.exec("alter table public.holdings add column updated_at timestamptz default now();create trigger trg_holdings_updated_at before update on public.holdings for each row execute function public.set_updated_at();create trigger trg_investment_transactions_updated_at before update on public.investment_transactions for each row execute function public.set_updated_at();alter table public.investment_cost_lots alter column quantity_remaining type numeric(18,6),alter column cost_per_share type numeric(18,4);");
await db.exec(readFileSync('./supabase/migrations/20261223170605_verified_native_dividend_basis_resolution.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261223171451_exact_split_ledger_correction.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261223175058_exact_ordinary_lot_cache_repair.sql','utf8'));
const id=n=>'10000000-0000-0000-0000-'+String(n).padStart(12,'0');
const sym='LOTSYNTH',source=id(101),req=id(102),rreq=id(103);
const events=[
 {id:id(11),trade_date:'2025-03-10',trade_time:'09:00:00',rank:0,type:'buy',quantity:'4',price:'5',cash_sar:'75',source_hash:'a'.repeat(64)},
 {id:id(12),trade_date:'2025-03-10',trade_time:'10:00:00',rank:1,type:'buy',quantity:'4',price:'7',cash_sar:'105',source_hash:'b'.repeat(64)},
 {id:id(13),trade_date:'2025-03-10',trade_time:'11:00:00',rank:2,type:'sell',quantity:'4',price:'8',cash_sar:'120',source_hash:'c'.repeat(64)}
];
for (const e of events) await db.query("insert into investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency) values($1,$2,$3,$4,$5,$6,$7,$8,$9,$8::numeric*$9::numeric,'USD')",[e.id,u,invest,pf,e.trade_date,e.type,sym,e.quantity,e.price]);
await db.query("insert into holdings(id,user_id,portfolio_id,symbol,quantity,avg_cost,current_price,current_value,realized_pnl,unrealized_pnl) values($1,$2,$3,$4,4,6,9,36,4,null)",[id(20),u,pf,sym]);
for(const i of [0,1]) await db.query("insert into investment_cost_lots(id,user_id,portfolio_id,symbol,market,acquisition_date,quantity_remaining,cost_per_share,book_currency,source_transaction_id) values($1,$2,$3,$4,'US',$5,4,$6,'USD',$7)",[id(30+i),u,pf,sym,events[i].trade_date,events[i].price,events[i].id]);
const versions=(await db.query("select jsonb_object_agg(id::text,updated_at) v from investment_transactions where symbol=$1",[sym])).rows[0].v;
const p={id:source,account_id:invest,portfolio_id:pf,anchor_id:iAnchor,expected_cash:'196.17',symbol:sym,events,expected_versions:versions,reference_fx:'3.75',statement_evidence_hash:'d'.repeat(64),prior_audit_id:null};
const snapshot=async()=> (await db.query("select public.split_ledger_state($1,$2,$3,$4) r,public.split_ledger_other_state($1,$2,$3,$4) o",[u,invest,pf,sym])).rows[0];
await db.exec("set app.uid='"+u+"'"); const orig=await snapshot();
await db.exec("set app.uid='"+u+"';set role authenticated");
assert.equal((await db.query('select public.commit_exact_execution_evidence_batch($1::jsonb) r',[JSON.stringify([p])])).rows[0].r.ok,true);
const preview=async()=> (await db.query('select public.preview_exact_ordinary_lot_cache_repair($1,$2,$3) r',[source,iAnchor,req])).rows[0].r;
const apply=async(h)=>(await db.query('select public.commit_exact_ordinary_lot_cache_repair($1,$2,$3,$4) r',[source,iAnchor,req,h])).rows[0].r;
const a=await preview();assert.equal(a.consumed_lots,1);assert.equal(a.wac_average.numerator,'6');assert.equal(a.fifo_realized_exact_usd,'12');assert.equal(a.cash_delta,'0');assert.equal(a.applied,false);
await db.exec('reset role');assert.deepEqual(await snapshot(),orig);
await db.query("update investment_cost_lots set quantity_remaining=5 where id=$1",[id(30)]);
await db.exec('set role authenticated');await assert.rejects(apply(a.review_hash),/stale/);
await db.exec('reset role');await db.query("update investment_cost_lots set quantity_remaining=4 where id=$1",[id(30)]);await db.exec('set role authenticated');
await assert.rejects(apply('0'.repeat(64)),/stale/);assert.equal((await apply(a.review_hash)).applied,true);
await assert.rejects(apply(a.review_hash),/already corrected/);
await db.exec('reset role');const post=await snapshot();assert.deepEqual(post.o,orig.o);assert.deepEqual(post.r.rows,orig.r.rows);assert.equal(post.r.lots.length,2);assert.equal(post.r.lots[0].quantity_remaining,0);assert.equal(post.r.lots[1].quantity_remaining,4);assert.equal(post.r.holding.avg_cost,6);assert.equal(post.r.holding.realized_pnl,12);assert.equal(post.r.holding.quantity,4);
await db.exec("set app.uid='"+v+"';set role authenticated");await assert.rejects(preview(),/Approved owner Admin/);
await db.exec('reset role');await db.query("update public.users set role='Admin' where id=$1",[v]);await db.exec("set app.uid='"+v+"';set role authenticated");await assert.rejects(preview(),/Active ordinary source evidence required/);
await db.exec('reset role');await db.query("update public.users set role='Restricted' where id=$1",[v]);await db.exec("set app.uid='"+u+"';set role authenticated");
await assert.rejects(db.query('select public.revoke_exact_execution_evidence_batch($1,$2)',[id(104),[source]]),/Reverse exact lot repair/);
const rargs=[req,iAnchor,rreq,'Restore reviewed original'];
const rev=(await db.query('select public.preview_exact_ordinary_lot_cache_reversal($1,$2,$3,$4) r',rargs)).rows[0].r;
assert.equal(rev.applied,false);await assert.rejects(db.query('select public.reverse_exact_ordinary_lot_cache_repair($1,$2,$3,$4,$5)',[...rargs,'0'.repeat(64)]),/stale/);
assert.equal((await db.query('select public.reverse_exact_ordinary_lot_cache_repair($1,$2,$3,$4,$5) r',[...rargs,rev.review_hash])).rows[0].r.applied,true);
await db.exec('reset role');const restored=await snapshot();delete orig.r.holding.updated_at;delete restored.r.holding.updated_at;assert.deepEqual(restored,orig);
await db.close();console.log('PASS exact ordinary lot-only owner-scoped preview/cancel/apply/reversal; WAC differs from FIFO cost, preserved row/lot IDs and cash, stale/duplicate guards');
