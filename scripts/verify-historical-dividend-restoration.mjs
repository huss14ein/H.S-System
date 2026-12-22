import { PGlite } from '@electric-sql/pglite';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
const db = new PGlite();
const u='11111111-1111-1111-1111-111111111111', v='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
const account='22222222-2222-2222-2222-222222222222', other='bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb';
const pf='33333333-3333-3333-3333-333333333333', opf='cccccccc-cccc-cccc-cccc-cccccccccccc';
const anchor='44444444-4444-4444-4444-444444444444';
const batch='55555555-5555-5555-5555-555555555555', batch2='66666666-6666-6666-6666-666666666666';
await db.exec(`
CREATE ROLE anon; CREATE ROLE authenticated;
CREATE SCHEMA auth;
CREATE TABLE auth.users(id uuid PRIMARY KEY);
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql AS $$SELECT nullif(current_setting('app.uid',true),'')::uuid$$;
GRANT USAGE ON SCHEMA auth TO authenticated, anon;
GRANT EXECUTE ON FUNCTION auth.uid() TO authenticated,anon;
CREATE TABLE public.accounts(id uuid PRIMARY KEY,user_id uuid,type text,balance numeric,currency text,owner text);
CREATE TABLE public.investment_portfolios(id uuid PRIMARY KEY,user_id uuid,account_id uuid,owner text);
CREATE TABLE public.users(id uuid primary key,role text,approved boolean,signup_rejected boolean);
CREATE TABLE public.reconciliation_adjustments(id uuid PRIMARY KEY,user_id uuid,entity_type text,entity_id uuid,
  mechanism text,status text,reversed_by_adjustment_id uuid,effective_date date,actual_value numeric);
CREATE TABLE public.period_locks(user_id uuid,year_month text);
CREATE TABLE public.investment_transactions(id uuid PRIMARY KEY,user_id uuid,account_id uuid,portfolio_id uuid,date text,type text,
symbol text,quantity numeric,price numeric,total numeric,currency text,note text,idempotency_key text,UNIQUE(user_id,idempotency_key));
INSERT INTO auth.users VALUES ('${u}'),('${v}');
INSERT INTO public.accounts VALUES ('${account}','${u}','Investment',1234.56,'SAR',null),('${other}','${v}','Investment',555,'SAR',null);
INSERT INTO public.users VALUES ('${u}','Admin',true,false),('${v}','Restricted',true,false);
GRANT SELECT ON public.users TO authenticated; ALTER TABLE public.users ENABLE ROW LEVEL SECURITY; CREATE POLICY own_users ON public.users FOR SELECT TO authenticated USING(id=auth.uid());
INSERT INTO public.investment_portfolios VALUES ('${pf}','${u}','${account}',null),('${opf}','${v}','${other}',null);
INSERT INTO public.reconciliation_adjustments VALUES ('${anchor}','${u}','account','${account}','reconcile_balance','applied',null,(timezone('Asia/Riyadh',now()))::date,1234.56);
`);
for (const t of ['accounts','investment_portfolios','reconciliation_adjustments','period_locks','investment_transactions']) {
  await db.exec(`ALTER TABLE public.${t} ENABLE ROW LEVEL SECURITY; CREATE POLICY own ON public.${t} FOR ALL TO authenticated
  USING (user_id=auth.uid()) WITH CHECK(user_id=auth.uid()); GRANT SELECT,INSERT,UPDATE,DELETE ON public.${t} TO authenticated;`);
}
await db.exec(readFileSync('./supabase/migrations/20261222175351_historical_dividend_restoration.sql','utf8'));
await db.exec(`SET ROLE authenticated; SET app.uid='${u}';`);
const row=(hash,date,symbol='TST',currency='USD',amount=4.37)=>({source_hash:hash.repeat(64),posted_date:date,symbol,currency,amount});
const sample=[row('a','2025-02-11','TST','USD',15.1234),row('b','2026-04-07','ABC','SAR',23.12)];
const restore=async (rows=sample, b=batch, a=account,p=pf,balance=1234.56)=> (await db.query('select public.restore_historical_dividends($1,$2,$3,$4,$5,$6::jsonb) AS result',[a,p,anchor,balance,b,JSON.stringify(rows)])).rows[0].result;
const reverse=async(b=batch,a=account)=>(await db.query('select public.reverse_historical_dividend_batch($1,$2) AS result',[a,b])).rows[0].result;
const count=async(t)=>Number((await db.query(`select count(*) n from public.${t}`)).rows[0].n);
const cash=async()=>Number((await db.query('select balance from public.accounts where id=$1',[account])).rows[0].balance);
await assert.rejects(restore(sample,batch,other,opf),/not found/);
await assert.rejects(restore(sample,batch,account,opf),/does not belong/);
await assert.rejects(restore(sample,batch,account,pf,1234.57),/cash anchor/);
await assert.rejects(restore([sample[0],sample[0]]),/Duplicate or ambiguous/);
await assert.rejects(restore([sample[0],row('c','2999-01-01')]),/after anchor/);
await assert.rejects(restore([sample[0],row('c','2025-01-01','BAD','USD',-1)]),/Invalid statement/);
assert.equal(await count('investment_transactions'),0);
await db.query('insert into public.period_locks values($1,$2)',[u,'2025-02']);
await assert.rejects(restore(),/period locked/);
await db.query('delete from public.period_locks where user_id=$1',[u]);
assert.equal(await count('historical_dividend_restorations'),0);
// A legacy dividend matching the original date/amount must block restoration before any new pair exists.
await db.query("insert into public.investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency) values(gen_random_uuid(),$1,$2,$3,'2025-02-11','dividend','TST',0,0,15.1234,'USD')",[u,account,pf]);
await assert.rejects(restore(),/Possible pre-existing dividend/);
assert.equal(await count('historical_dividend_restorations'),0);
assert.equal(await count('investment_transactions'),1);
await db.query("delete from public.investment_transactions where symbol='TST'");
for (const [date, currency, amount] of [['2025-02-16','USD',15.1234], ['2025-02-16','SAR',57]]) {
  await db.query("insert into public.investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency) values(gen_random_uuid(),$1,$2,$3,$4,'dividend','TST',0,0,$5,$6)",[u,account,pf,date,amount,currency]);
  await assert.rejects(restore(),/Possible pre-existing dividend/);
  assert.equal(await count('historical_dividend_restorations'),0);
  await db.query("delete from public.investment_transactions where symbol='TST'");
}
let a=await restore();
assert.equal(a.rows,2);assert.equal(a.cash_delta,0);assert.equal(await cash(),1234.56);
assert.equal(await count('investment_transactions'),4);assert.equal(await count('historical_dividend_restorations'),2);
const sums=(await db.query(`select currency,sum(case when type='dividend' then total else -total end) as net from public.investment_transactions group by currency`)).rows;
assert(sums.every(s=>Number(s.net)===0));
assert((await db.query("select count(*) n from public.investment_transactions where type='withdrawal' and note like 'reconciliation:historical_basis:%'")).rows[0].n==2);
assert.equal((await restore()).already_applied,true);
await assert.rejects(db.query("update public.reconciliation_adjustments set status='reversed' where id=$1",[anchor]),/Reverse active/);
await assert.rejects(db.query("insert into public.investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency) values(gen_random_uuid(),$1,$2,$3,'2025-02-11','dividend','TST',0,0,15.1234,'USD')",[u,account,pf]),/Possible duplicate/);
await assert.rejects(restore(sample,batch2),/already used/);
await assert.rejects(restore([{...sample[0],amount:4},sample[1]]),/Conflicting/);
await assert.rejects(db.exec("update public.investment_transactions set total=1 where type='dividend'"),/cannot be edited/);
await assert.rejects(db.exec("delete from public.investment_transactions where type='withdrawal'"),/cannot be deleted/);
// Direct audit writes must be forbidden even for an approved Admin.
await assert.rejects(db.exec("update public.historical_dividend_restorations set reversed_at=now()"),/permission denied/);
await assert.rejects(db.exec("insert into public.historical_dividend_restorations select * from public.historical_dividend_restorations"),/permission denied/);
await db.query('insert into public.period_locks values($1,$2)',[u,'2025-02']);
await assert.rejects(reverse(),/period locked/);
assert.equal(await count('investment_transactions'),4);
await db.query('delete from public.period_locks where user_id=$1',[u]);
// New genuine cash activity may have happened since the verified anchor. Reversal stays cash-neutral.
await db.query('update public.accounts set balance=balance+6 where id=$1',[account]);
assert.equal((await restore()).already_applied,true);
assert.equal((await reverse()).reversed_rows,2);
assert.equal(await cash(),1240.56);
assert.equal(await count('investment_transactions'),0);assert.equal(await count('historical_dividend_restorations'),2);
assert.equal((await reverse()).reversed_rows,0);
await assert.rejects(restore(),/Conflicting or incomplete/);
await db.exec(`SET app.uid='${v}';`);
assert.equal(await count('historical_dividend_restorations'),0);
await assert.rejects(reverse(batch,account),/Only approved/);
await assert.rejects(restore(sample,batch,other,opf,555),/Only approved/);
await db.exec(`RESET ROLE; UPDATE public.users SET role='Admin' WHERE id='${v}'; SET ROLE authenticated; SET app.uid='${v}';`);
await assert.rejects(restore(sample,batch,account,pf,1240.56),/not found/);
await assert.rejects(reverse(batch,account),/not found/);
assert.equal(await count('historical_dividend_restorations'),0);
await db.exec('RESET ROLE; SET ROLE anon;');
await assert.rejects(restore(),/permission denied/);
await db.close();
console.log('PASS: atomic restore, duplicate/partial refusal, lock, owner/currency guards, audit consistency, immutable legs, idempotency and reversal without balance mutation.');
