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
CREATE TABLE public.investment_portfolios(id uuid primary key,user_id uuid,account_id uuid,owner text,currency text);
CREATE TABLE public.reconciliation_adjustments(id uuid primary key,user_id uuid,entity_type text,entity_id uuid,mechanism text,status text,reversed_by_adjustment_id uuid,effective_date date,actual_value numeric);
CREATE TABLE public.period_locks(user_id uuid,year_month text);
CREATE TABLE public.transactions(id uuid primary key,user_id uuid,date date,description text,amount numeric,type text,"accountId" uuid,category text,"transferGroupId" uuid,"transferRole" text,note text,status text);
CREATE TABLE public.investment_transactions(id uuid primary key,user_id uuid,account_id uuid,portfolio_id uuid,date text,type text,symbol text,quantity numeric,price numeric,total numeric,currency text,linked_cash_account_id uuid,note text,idempotency_key text,unique(user_id,idempotency_key));
CREATE TABLE public.liabilities(id uuid primary key,user_id uuid,account_id uuid,amount numeric);
INSERT INTO auth.users VALUES('${u}'),('${v}');
INSERT INTO public.users VALUES('${u}','Admin',true,false),('${v}','Restricted',true,false);
INSERT INTO public.accounts VALUES('${bank}','${u}','Checking',730.41,'SAR',null),('${card}','${u}','Credit',-126.82,'SAR',null),('${invest}','${u}','Investment',196.17,'SAR',null),('${other}','${v}','Checking',12.34,'SAR',null);
INSERT INTO public.investment_portfolios VALUES('${pf}','${u}','${invest}',null,'USD');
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
await db.exec(readFileSync('./supabase/migrations/20261223120000_broker_statement_snapshots.sql','utf8'));
await db.exec(`SET ROLE authenticated; SET app.uid='${u}'`);

const args=[p1,invest,pf,'SAR','2025-03-31',null,1234.56,25.33,1400,100,'owner_confirmed','a'.repeat(64),'b'.repeat(64),true,true,true,null];
const call=async(a=args)=>(await db.query('select public.record_broker_statement_snapshot('+a.map((_,i)=>'$'+(i+1)).join(',')+') result',a)).rows[0].result;
await assert.rejects(call(args.map((x,i)=>i===13?false:x)),/Same-cutoff/);
await assert.rejects(call(args.map((x,i)=>i===3?'USD':x)),/matching|personal/);
await assert.rejects(call(args.map((x,i)=>i===6?1234.567:x)),/check constraint/);
const sibling='dddddddd-dddd-dddd-dddd-dddddddddddd';
await db.query('insert into investment_portfolios(id,user_id,account_id,owner,currency) values($1,$2,$3,null,$4)',[sibling,u,invest,'USD']);
await assert.rejects(call(),/multiple sleeves/);
await db.query('delete from investment_portfolios where id=$1',[sibling]);
await db.query("update investment_portfolios set owner='Managed person' where id=$1",[pf]);await assert.rejects(call(),/matching portfolio/);
await db.query('update investment_portfolios set owner=null where id=$1',[pf]);
assert.equal((await db.query('select currency from investment_portfolios where id=$1',[pf])).rows[0].currency,'USD');
assert.equal((await call()).cash_delta,0);
assert.equal((await call()).already_saved,true);
let row=(await db.query('select total_value,net_capital,gain_loss,roi_percent,mark_source from broker_statement_snapshots')).rows[0];
assert.equal(Number(row.total_value),1259.89);assert.equal(Number(row.net_capital),1300);assert.equal(Number(row.gain_loss),-40.11);assert.equal(Number(row.roi_percent),-3.09);assert.equal(row.mark_source,'owner_confirmed');
await assert.rejects(call(args.map((x,i)=>i===0?p2:i===11?'c'.repeat(64):x)),/same-cutoff/);
assert.equal((await call(args.map((x,i)=>i===0?p2:i===6?1300:i===11?'c'.repeat(64):i===16?p1:x))).cash_delta,0);
assert.equal(Number((await db.query('select count(*) n from broker_statement_snapshots')).rows[0].n),2);
assert.equal(Number((await db.query('select balance from accounts where id=$1',[invest])).rows[0].balance),196.17);
assert.equal(Number((await db.query('select count(*) n from investment_transactions')).rows[0].n),0);
const p3='eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee';
assert.equal((await call(args.map((x,i)=>i===0?p3:i===4?'2025-04-01':i===8?100:i===9?100:i===11?'d'.repeat(64):x))).cash_delta,0);
assert.equal((await db.query('select roi_percent from broker_statement_snapshots where id=$1',[p3])).rows[0].roi_percent,null);
await assert.rejects(call(args.map((x,i)=>i===0?'ffffffff-ffff-ffff-ffff-ffffffffffff':i===4?'2025-04-02':i===5?'2025-04-01T00:00:00Z':i===11?'e'.repeat(64):x)),/Same-cutoff/);
await assert.rejects(db.exec('delete from broker_statement_snapshots'),/permission denied/);
await db.exec(`SET app.uid='${v}'`);assert.equal(Number((await db.query('select count(*) n from broker_statement_snapshots')).rows[0].n),0);await assert.rejects(call(),/Approved Admin/);
await db.exec(`RESET ROLE; UPDATE public.users SET role='Admin' WHERE id='${v}'; SET ROLE authenticated; SET app.uid='${v}';`);await assert.rejects(call(),/personal investment account/);
await db.exec('RESET ROLE;SET ROLE anon');await assert.rejects(call(),/permission denied/);
await db.close();console.log('PASS broker snapshot exact dated arithmetic, explicit proof labels, verified scope and supersession, no ledger change');
