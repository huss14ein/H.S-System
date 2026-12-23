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
for(const table of ['holdings','corporate_action_events','investment_cost_lots']) await db.exec("ALTER TABLE public."+table+" ENABLE ROW LEVEL SECURITY; CREATE POLICY owned_exact_read ON public."+table+" FOR SELECT TO authenticated USING(user_id=auth.uid()); GRANT SELECT ON public."+table+" TO authenticated;");
const hA='a1111111-1111-1111-1111-111111111111',bA='a2222222-2222-2222-2222-222222222222',sA='a4444444-4444-4444-4444-444444444444',audit='a5555555-5555-5555-5555-555555555555';
await db.query("insert into holdings values($1,$2,$3,'AUDIT',1,51.235,50,50,-11.24,null)",[hA,u,pf]);
await db.query("insert into investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency) values($1,$2,$3,$4,'2025-03-10','buy','AUDIT',2,51.235,102.47,'USD'),($5,$2,$3,$4,'2025-03-10','sell','AUDIT',1,40,40,'USD')",[bA,u,invest,pf,sA]);
const auditEvents=[
 {id:bA,trade_date:'2025-03-10',trade_time:'09:10:00',rank:0,type:'buy',quantity:'2',price:'51.235',source_hash:'a'.repeat(64),cash_sar:'384.2625'},
 {id:sA,trade_date:'2025-03-10',trade_time:'10:00:00',rank:1,type:'sell',quantity:'1',price:'40',source_hash:'b'.repeat(64),cash_sar:'150'}
];
const versionFor=async(sym)=>(await db.query("select jsonb_object_agg(id::text,updated_at) versions from investment_transactions where symbol=$1",[sym])).rows[0].versions;
const auditVersions=await versionFor('AUDIT');
await db.exec("set role authenticated;set app.uid='"+u+"'");
const oldPlan={p_id:audit,p_account:invest,p_portfolio:pf,p_symbol:'AUDIT',p_anchor:iAnchor,p_balance:196.17,p_before:auditVersions,p_events:auditEvents,p_old_quantity:1,p_old_average:51.235,p_expected_quantity:1,p_expected_average:51.235,p_expected_cash_delta_usd:0};
assert.equal((await db.query("select public.apply_verified_trade_history_batch($1::jsonb) r",[JSON.stringify([oldPlan])])).rows[0].r.ok,true);
await db.exec("reset role");
// Two ordinary symbol fixtures. Older cache deliberately incorrect: authoritative
// consumer must derive from exact source facts, not 'realized_pnl' or rounded WAC.
const id=(v)=>'10000000-0000-0000-0000-'+String(v).padStart(12,'0');
await db.query("insert into holdings values($1,$2,$3,'ALIGNED',2,1.6667,2,4,999.99,null),($4,$2,$3,'PENDING',1,51.23,40,40,999.99,null),($5,$2,$3,'SETTLE',0,0,0,0,999.99,null)",[id(1),u,pf,id(2),id(3)]);
for(const [rid,symbol,type,quantity,price,total] of [[id(11),'ALIGNED','buy','1','1','1'],[id(12),'ALIGNED','buy','2','2','4'],[id(13),'ALIGNED','sell','1','3','3'],[id(21),'PENDING','buy','2','51.23','102.46'],[id(22),'PENDING','sell','1','40','40'],[id(41),'SETTLE','buy','1','2','2'],[id(42),'SETTLE','sell','1','3','3']]){
 await db.query("insert into investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency) values($1,$2,$3,$4,'2025-03-10',$5,$6,$7,$8,$9,'USD')",[rid,u,invest,pf,type,symbol,quantity,price,total]);
}
const row=(id,rank,type,quantity,price,cash,hash)=>({id,trade_date:'2025-03-10',trade_time:'09:00:0'+rank,rank,type,quantity,price,cash_sar:cash,source_hash:hash.repeat(64)});
const aligned=[row(id(11),0,'buy','1','1','3.75','c'),row(id(12),1,'buy','2','2','15','d'),row(id(13),2,'sell','1','3','11.25','e')];
const pending=[row(id(21),0,'buy','2','51.235','384.2625','f'),row(id(22),1,'sell','1','40','150.000001','0')];
const settle=[row(id(41),0,'buy','1','2','7.5','3'),row(id(42),1,'sell','1','3','11.250001','4')];
const make=(idv,symbol,events,expected_versions)=>({id:idv,account_id:invest,portfolio_id:pf,anchor_id:iAnchor,expected_cash:'196.17',symbol,events,expected_versions,reference_fx:'3.75',statement_evidence_hash:'1'.repeat(64),prior_audit_id:null});
const plans=[make(id(31),'ALIGNED',aligned,await versionFor('ALIGNED')),make(id(34),'SETTLE',settle,await versionFor('SETTLE'))];
const pendingPlan=make(id(32),'PENDING',pending,await versionFor('PENDING'));
const snap=async()=>JSON.stringify((await db.query("select (select jsonb_agg(to_jsonb(x) order by id) from accounts x where user_id=auth.uid()) accounts,(select jsonb_agg(to_jsonb(x) order by id) from investment_transactions x where user_id=auth.uid()) ledger,(select jsonb_agg(to_jsonb(x) order by id) from holdings x where user_id=auth.uid()) holdings,(select jsonb_agg(to_jsonb(x) order by id) from investment_cost_lots x where user_id=auth.uid()) lots")).rows[0]);
const original=await snap();
const write=async(p=plans)=>(await db.query("select public.commit_exact_execution_evidence_batch($1::jsonb) r",[JSON.stringify(p)])).rows[0].r;
const read=async()=>(await db.query("select public.read_exact_execution_evidence_scope($1) r",[pf])).rows[0].r;
await db.exec("set role authenticated;set app.uid='"+v+"'");
await assert.rejects(write(),/Admin required/);await assert.rejects(read(),/Owned personal USD/);
await db.exec("reset role;set app.uid='"+u+"';set role authenticated");
await assert.rejects(write([plans[0],{...plans[1],expected_versions:{}}]),/versions changed/);
assert.equal(Number((await db.query("select count(*) n from exact_execution_evidence_commits")).rows[0].n),0,'whole batch rollback');
await assert.rejects(write([{...plans[0],events:[{...aligned[0],quantity:1},...aligned.slice(1)]}]),/decimals must be strings/);
await assert.rejects(write([plans[0],pendingPlan]),/separate exact correction/);
assert.equal(Number((await db.query("select count(*) n from exact_execution_evidence_commits")).rows[0].n),0,'mismatch rejects whole batch');
const preview=async(p=plans)=>(await db.query('select public.preview_commit_exact_execution_evidence_batch($1::jsonb) r',[JSON.stringify(p)])).rows[0].r;
assert.equal((await preview()).rows,2);await assert.rejects(preview([pendingPlan]),/separate exact correction/);assert.equal(await snap(),original);
assert.equal((await write()).source_evidence_only,true);
assert.equal((await write()).results.every(x=>x.already_recorded),true);
await assert.rejects(write([plans[0],{...plans[1],statement_evidence_hash:'2'.repeat(64)}]),/Conflicting immutable evidence retry/);
assert.equal(await snap(),original,'Writer does not mutate cash, ledger, holdings or cost lots');
assert.equal(Number((await db.query("select count(*) n from exact_execution_evidence_facts")).rows[0].n),5);
await assert.rejects(db.exec("update exact_execution_evidence_commits set symbol='OTHER'"),/permission denied|Immutable/);
const contracts=await read(),projection=buildExactVerifiedRealizedProjection(contracts);
assert.equal(projection.verifiedCount,3);assert.equal(projection.totalSymbols,4);
assert.deepEqual(projection.verifiedGrossSubtotalUsd,{numerator:'-1647',denominator:'200'}); // gross FIFO 2 + 1 - 11.235
const exact=projection.rows.find(x=>x.symbol==='ALIGNED');assert.equal(exact.exactBasisSource,'exact_committed_source_facts');
assert.deepEqual(exact.grossFifoUsd,{numerator:'2',denominator:'1'});
assert.deepEqual(exact.openWacAverageUsd,{numerator:'5',denominator:'3'});
assert.deepEqual(exact.openWacBasisUsd,{numerator:'10',denominator:'3'});
assert.equal(projection.rows.find(x=>x.symbol==='AUDIT').exactBasisSource,'existing_immutable_trade_audit');
assert.equal(projection.rows.find(x=>x.symbol==='PENDING').status,'incomplete');
const settlement=projection.rows.find(x=>x.symbol==='SETTLE');assert.equal(settlement.status,'verified_gross_basis');assert.deepEqual(settlement.grossFifoUsd,{numerator:'1',denominator:'1'});assert.deepEqual(settlement.unclassifiedDifferenceSar,{numerator:'1',denominator:'1000000'});assert.equal(settlement.netRealized,'unavailable');
assert.equal(projection.netRealized,'unavailable');assert.equal(projection.notPortfolioRoi,true);
const dupPlan=make(id(33),'AUDIT',auditEvents,await versionFor('AUDIT'));
await assert.rejects(write([dupPlan]),/already supplies source evidence/);
const revoke=async(ids=[id(31),id(34)],batch=id(99))=>(await db.query('select public.revoke_exact_execution_evidence_batch($1,$2::uuid[]) r',[batch,ids])).rows[0].r;
await assert.rejects(revoke([id(31),id(404)]),/Complete owned revocation scope/);
assert.equal(Number((await db.query("select count(*) n from exact_execution_evidence_revocations")).rows[0].n),0);
assert.equal((await revoke()).rows,2);assert.equal((await revoke()).rows,2);
assert.equal(buildExactVerifiedRealizedProjection(await read()).verifiedCount,1);assert.equal(await snap(),original);await assert.rejects(write(),/revoked/);
await db.exec("reset role");await db.query("update holdings set quantity=3 where id=$1",[id(1)]);await db.exec("set role authenticated");
assert.equal(buildExactVerifiedRealizedProjection(await read()).rows.find(x=>x.symbol==='ALIGNED').status,'incomplete');
console.log('PASS exact source evidence atomic writer + canonical reader: whole batch rollback, immutable idempotency, source/ledger separation, exact WAC fractions, gross FIFO independent of legacy rounded holding cache, existing audit included once, mismatches fail closed, unchanged account/ledger/holding/lots, wrong owner rejected.');
await db.close();
