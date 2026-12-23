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
for(const table of ["holdings","corporate_action_events","investment_cost_lots"]) await db.exec("ALTER TABLE public."+table+" ENABLE ROW LEVEL SECURITY; CREATE POLICY owned_exact_read ON public."+table+" FOR SELECT TO authenticated USING(user_id=auth.uid()); GRANT SELECT ON public."+table+" TO authenticated;");
await db.exec(readFileSync('./supabase/migrations/20261223161000_exact_equivalent_group_source_evidence.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261223161100_exact_native_sar_source_evidence.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261223161231_exact_group_singleton_date_correction.sql','utf8'));
const id=n=>'10000000-0000-0000-0000-'+String(n).padStart(12,'0');
const events=[{id:id(11),trade_date:'2025-03-10',trade_time:'09:00:00',rank:0,type:'buy',quantity:'2',price:'4',cash_sar:'30',source_hash:'a'.repeat(64)},{id:id(12),trade_date:'2025-03-10',trade_time:'09:00:01',rank:1,type:'buy',quantity:'2',price:'4',cash_sar:'30',source_hash:'b'.repeat(64)},{id:id(13),trade_date:'2025-03-11',trade_time:'09:00:00',rank:0,type:'buy',quantity:'1',price:'5',cash_sar:'18.75',source_hash:'c'.repeat(64)}];
await db.query("insert into holdings values($1,$2,$3,'SYNTH',5,4.2,5,25,0,null)",[id(2),u,pf]);
for(let i=0;i<3;i++){
 const e=events[i],dt=i===2?'2025-03-12':e.trade_date;
 await db.query("insert into investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency) values($1,$2,$3,$4,$5,'buy','SYNTH',$6,$7,$8,'USD')",[id(21+i),u,invest,pf,dt,e.quantity,e.price,i===2?'5':'8']);
 await db.query("insert into investment_cost_lots(id,user_id,portfolio_id,symbol,market,acquisition_date,quantity_remaining,cost_per_share,book_currency,source_transaction_id) values($1,$2,$3,'SYNTH','US',$4,$5,$6,'USD',$7)",[id(41+i),u,pf,dt,e.quantity,e.price,id(21+i)]);
}
const expected_versions=(await db.query("select jsonb_object_agg(id::text,updated_at) versions from investment_transactions where symbol='SYNTH'")).rows[0].versions;
const gp={id:id(31),account_id:invest,portfolio_id:pf,symbol:'SYNTH',anchor_id:iAnchor,expected_cash:'196.17',expected_versions,statement_evidence_hash:'1'.repeat(64),reference_fx:'3.75',events,groups:[{id:id(32),source_ids:[id(11),id(12)],legacy_ids:[id(21),id(22)]},{id:id(33),source_ids:[id(13)],legacy_ids:[id(23)]}]};
const expected_lot=(await db.query("select to_jsonb(l) x from investment_cost_lots l where id=$1",[id(43)])).rows[0].x;
const p={id:id(51),commit_id:gp.id,group_id:id(33),anchor_id:iAnchor,expected_cash:'196.17',expected_lot};
await db.exec("set app.uid='"+u+"';set role authenticated");
assert.equal((await db.query("select public.commit_exact_equivalent_group_batch($1::jsonb) r",[JSON.stringify([gp])])).rows[0].r.results[0].ledger_field_difference_count,1);
const read=async()=>(await db.query('select public.read_exact_execution_evidence_scope($1) r',[pf])).rows[0].r;
const preview=async(p)=>(await db.query('select public.preview_exact_group_singleton_date_correction($1::jsonb) r',[JSON.stringify(p)])).rows[0].r;
const commit=async(p)=>(await db.query('select public.commit_exact_group_singleton_date_correction($1::jsonb) r',[JSON.stringify(p)])).rows[0].r;
assert.equal((await read()).symbols[0].state,'incomplete');await assert.rejects(preview({...p,group_id:id(32)}),/singleton eligible/);
assert.equal((await preview(p)).new_date,'2025-03-11');
assert.equal((await db.query('select count(*) n from exact_group_singleton_date_corrections')).rows[0].n,0);
assert.equal((await commit(p)).ledger_date_corrected,true);
assert.equal((await commit(p)).already_recorded,true);
const scoped=await read();assert.equal(scoped.symbols[0].state,'verified_gross_basis');assert.equal(buildExactVerifiedRealizedProjection(scoped).verifiedCount,1);
assert.equal((await db.query("select date from investment_transactions where id=$1",[id(23)])).rows[0].date,'2025-03-11');
assert.equal((await db.query("select acquisition_date::text d from investment_cost_lots where id=$1",[id(43)])).rows[0].d,'2025-03-11');
const rev={id:id(52),correction_id:p.id,anchor_id:iAnchor,expected_cash:'196.17',reason:'Restore reviewed original date'};
const previewRev=async(p)=>(await db.query('select public.preview_exact_group_singleton_date_reversal($1::jsonb) r',[JSON.stringify(p)])).rows[0].r;
const reverse=async(p)=>(await db.query('select public.reverse_exact_group_singleton_date_correction($1::jsonb) r',[JSON.stringify(p)])).rows[0].r;
assert.equal((await previewRev(rev)).new_date,'2025-03-12');
assert.equal(Number((await db.query('select count(*) n from exact_group_singleton_date_reversals')).rows[0].n),0);
assert.equal((await db.query("select date from investment_transactions where id=$1",[id(23)])).rows[0].date,'2025-03-11');
assert.equal((await reverse(rev)).ledger_date_reversed,true);assert.equal((await reverse(rev)).already_reversed,true);
assert.equal((await db.query("select date from investment_transactions where id=$1",[id(23)])).rows[0].date,'2025-03-12');
assert.equal((await db.query("select acquisition_date::text d from investment_cost_lots where id=$1",[id(43)])).rows[0].d,'2025-03-12');
const restored=await read();assert.equal(restored.symbols[0].state,'incomplete');assert.equal(restored.symbols[0].equivalentGroupSource.ledgerFieldDifferenceCount,1);assert.equal(buildExactVerifiedRealizedProjection(restored).verifiedCount,0);
assert.equal(Number((await db.query('select count(*) n from exact_group_singleton_date_corrections')).rows[0].n),1);
assert.equal(Number((await db.query('select count(*) n from exact_group_singleton_date_reversals')).rows[0].n),1);
await assert.rejects(reverse({...rev,reason:'Conflicting source review'}),/Conflicting or stale reversal retry/);
await assert.rejects(commit(p),/Correction reversed/);
await db.close();console.log('PASS unique date-only correction and immutable reversal, no economic mutation, original and successor source retained, duplicate group blocked');
