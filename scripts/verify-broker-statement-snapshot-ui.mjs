import {chromium} from '@playwright/test';
import {createServer} from 'vite';
import react from '@vitejs/plugin-react';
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


process.env.VITE_SUPABASE_URL='http://127.0.0.1:54321';process.env.VITE_SUPABASE_ANON_KEY='synthetic-key-no-production';
const server=await createServer({configFile:false,plugins:[react()],server:{host:'127.0.0.1',port:5196,strictPort:true}});
await server.listen();let browser,calls=0;
try{
 browser=await chromium.launch({executablePath:process.env.FINOVA_TEST_CHROMIUM||undefined,headless:true,args:['--no-sandbox','--no-zygote','--single-process','--disable-gpu']});
 const page=await browser.newPage({viewport:{width:Number(process.env.FINOVA_TEST_WIDTH||390),height:844},isMobile:true,hasTouch:true});
 page.on('pageerror',e=>console.error('PAGE ERROR',e));
 await page.route('http://127.0.0.1:54321/**',async route=>{
 const req=route.request(),url=new URL(req.url()),headers={'access-control-allow-origin':'*','access-control-allow-headers':'*','access-control-allow-methods':'GET,POST,OPTIONS','content-type':'application/json'};
 if(req.method()==='OPTIONS')return route.fulfill({status:204,headers});
 try{let result;
 if(url.pathname.endsWith('/rpc/record_broker_statement_snapshot')){calls++;const p=req.postDataJSON();const args=[p.p_id,p.p_account,p.p_portfolio,p.p_currency,p.p_as_of,p.p_exact_cutoff,p.p_equities,p.p_cash,p.p_deposits,p.p_withdrawals,p.p_mark_source,p.p_mark_hash,p.p_capital_hash,p.p_same_cutoff_verified,p.p_exclusive_equities_verified,p.p_capital_verified,p.p_supersedes];result=(await db.query('select public.record_broker_statement_snapshot('+args.map((_,i)=>'$'+(i+1)).join(',')+') result',args)).rows[0].result;}
 else if(url.pathname.endsWith('/broker_statement_snapshots'))result=(await db.query('select * from public.broker_statement_snapshots')).rows;
 else throw Error('Unsupported fixture route');
 return route.fulfill({status:200,headers,body:JSON.stringify(result)});
 }catch(e){return route.fulfill({status:400,headers,body:JSON.stringify({message:String(e.message)})});}
 });
 await page.goto('http://127.0.0.1:5196/e2e/fixtures/broker-snapshot.html');
 await page.getByText('Dated broker statement value and ROI',{exact:true}).click();
 const submit=page.getByRole('button',{name:'Record dated broker snapshot'});
 assert(await submit.isDisabled());
 await page.getByLabel('Broker account portfolio').selectOption(pf);
 assert((await page.getByLabel('Broker account portfolio').locator('option:checked').textContent()).includes('statement SAR · book USD'));
 for(const [label,value] of Object.entries({'Statement as-of date':'2025-03-31','Equities only value':'1234.56','Broker cash at same cutoff':'25.33','Verified gross external deposits':'1400','Verified gross external withdrawals':'100','Mark evidence SHA-256':'a'.repeat(64),'Capital evidence SHA-256':'b'.repeat(64)}))await page.getByLabel(label,{exact:true}).fill(value);
 for(const box of await page.getByRole('checkbox').all())await box.check();
 await submit.click();await page.getByRole('button',{name:'Save dated snapshot'}).click();
 await page.getByText('Dated snapshot saved. No ledger changes.',{exact:true}).waitFor();
 await page.getByText('Gain/loss -40.11 SAR · ROI -3.09%',{exact:true}).waitFor();assert.equal(calls,1);
 await page.getByText('Statement currency SAR · portfolio book USD · no FX conversion',{exact:true}).waitFor();
 assert.equal(Number((await db.query('select count(*) n from investment_transactions')).rows[0].n),0);
 assert.equal(Number((await db.query('select balance from accounts where id=$1',[invest])).rows[0].balance),196.17);
 await db.query("insert into investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency) values(gen_random_uuid(),$1,$2,$3,'2025-04-01','buy','SYNTH',1,10,10,'SAR')",[u,invest,pf]);
 await page.getByRole('button',{name:'Show dated read-only view'}).click();
 await page.getByText('Gain/loss -40.11 SAR · ROI -3.09%',{exact:true}).waitFor();
 await page.getByText('Owner-confirmed mark · Capital statement verified · Historical only',{exact:true}).waitFor();
 assert.equal(await submit.count(),0);
 await page.getByRole('button',{name:'Switch fixture to restricted'}).click();assert.equal(await submit.count(),0);
 console.log('PASS mobile broker snapshot capture exact dated ROI; zero live ledger mutation');
}finally{await browser?.close();await server.close();await db.close();}
