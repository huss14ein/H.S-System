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
CREATE TABLE public.investment_portfolios(id uuid primary key,user_id uuid,account_id uuid,owner text);
CREATE TABLE public.reconciliation_adjustments(id uuid primary key,user_id uuid,entity_type text,entity_id uuid,mechanism text,status text,reversed_by_adjustment_id uuid,effective_date date,actual_value numeric);
CREATE TABLE public.period_locks(user_id uuid,year_month text);
CREATE TABLE public.transactions(id uuid primary key,user_id uuid,date date,description text,amount numeric,type text,"accountId" uuid,category text,"transferGroupId" uuid,"transferRole" text,note text,status text, "budgetCategory" text,budget_category text,subcategory text, "transactionNature" text,transaction_nature text,"expenseType" text,expense_type text,category_id uuid, transfer_group_id uuid,transfer_role text,"recurringId" uuid,recurring_id uuid,"statementId" uuid,reconciliation_adjustment_id uuid,updated_at timestamptz default now());
CREATE TABLE public.investment_transactions(id uuid primary key,user_id uuid,account_id uuid,portfolio_id uuid,date text,type text,symbol text,quantity numeric,price numeric,total numeric,currency text,linked_cash_account_id uuid,note text,idempotency_key text,unique(user_id,idempotency_key));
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
await db.exec(`SET ROLE authenticated; SET app.uid='${u}'`);
process.env.VITE_SUPABASE_URL='http://127.0.0.1:54321';
process.env.VITE_SUPABASE_ANON_KEY='synthetic-key-no-production';
const server=await createServer({configFile:false,plugins:[react()],server:{host:'127.0.0.1',port:5188,strictPort:true}});
await server.listen();
let browser,applied=0,reversed=0,repaired=0;
const legacy='dddddddd-dddd-dddd-dddd-dddddddddddd';
await db.query(`insert into transactions(id,user_id,date,description,amount,type,"accountId",category,status,"budgetCategory") values($1,$2,'2025-06-13','Legacy investment contribution',-41.57,'expense',$3,'Savings & Investments','Approved','Savings & Investments')`,[legacy,u,bank]);
const balances=async()=> (await db.query('select id,balance from accounts order by id')).rows.map(r=>[r.id,Number(r.balance)]);
const before=await balances();
try{
 browser=await chromium.launch({executablePath:process.env.FINOVA_TEST_CHROMIUM||undefined,headless:true,args:['--no-sandbox']});
 const page=await browser.newPage();
 await page.route('http://127.0.0.1:54321/**',async route=>{
   const req=route.request(),url=new URL(req.url());
   const headers={'access-control-allow-origin':'*','access-control-allow-headers':'*','access-control-allow-methods':'GET,POST,OPTIONS','content-type':'application/json'};
   if(req.method()==='OPTIONS')return route.fulfill({status:204,headers});
   try{
     let result;
     if(url.pathname.endsWith('/rpc/restore_historical_transfer')){
       applied++;const p=req.postDataJSON();
       assert.equal(p.p_debit_balance,730.41);
       result=(await db.query('select public.restore_historical_transfer($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14) result',
         [p.p_id,p.p_debit_account,p.p_credit_account,p.p_debit_anchor,p.p_credit_anchor,p.p_debit_balance,p.p_credit_balance,p.p_debit_date,p.p_credit_date,p.p_debit_source_hash,p.p_credit_source_hash,p.p_currency,p.p_amount,p.p_investment_portfolio])).rows[0].result;
     }else if(url.pathname.endsWith('/rpc/repair_historical_investment_debit')){
       repaired++;const p=req.postDataJSON();
       result=(await db.query('select public.repair_historical_investment_debit($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15,$16) result',
         [p.p_id,p.p_debit_account,p.p_credit_account,p.p_debit_anchor,p.p_credit_anchor,p.p_debit_balance,p.p_credit_balance,p.p_debit_date,p.p_credit_date,p.p_debit_source_hash,p.p_credit_source_hash,p.p_currency,p.p_amount,p.p_investment_portfolio,p.p_existing_debit_id,p.p_existing_updated_at])).rows[0].result;
     }else if(url.pathname.endsWith('/transactions')){
       const id=url.searchParams.get('id')?.replace(/^eq\./,'');assert.equal(id,legacy);
       result=(await db.query('select id,date::text,description,amount,category,status,updated_at from transactions where id=$1',[id])).rows;
     }else if(url.pathname.endsWith('/rpc/reverse_historical_transfer')){
       reversed++;result=(await db.query('select public.reverse_historical_transfer($1) result',[req.postDataJSON().p_id])).rows[0].result;
     }else if(url.pathname.endsWith('/historical_transfer_restorations')){
       result=(await db.query('select id,debit_account_id,credit_account_id,debit_date,credit_date,amount,currency,reversed_at from public.historical_transfer_restorations order by created_at desc')).rows;
     }else return route.fulfill({status:404,headers,body:'{"message":"Unsupported fixture route"}'});
     return route.fulfill({status:200,headers,body:JSON.stringify(result)});
   }catch(e){return route.fulfill({status:400,headers,body:JSON.stringify({message:String(e.message)})});}
 });
 await page.goto('http://127.0.0.1:5188/e2e/fixtures/historical-transfer.html');
 await page.getByText('Restore verified historical transfer',{exact:true}).click();
 async function prepare(credit,amount,dates,hashes,existing=false){
   await page.getByLabel('Debit account',{exact:false}).selectOption(bank);
   await page.getByLabel('Credit account',{exact:false}).selectOption(credit);
   await page.getByLabel('Debit posting date').fill(dates[0]);
   await page.getByLabel('Credit posting date').fill(dates[1]);
   await page.getByLabel('Debit statement source hash').fill(hashes[0].repeat(64));
   await page.getByLabel('Credit statement source hash').fill(hashes[1].repeat(64));
   await page.getByLabel('Verified equal principal',{exact:false}).fill(amount);
   if(credit===invest)await page.getByLabel('Investment portfolio').selectOption(pf);
   if(existing)await page.getByLabel('Verified existing bank debit',{exact:false}).selectOption(legacy);
   await page.getByRole('checkbox').check();
   await page.getByRole('button',{name:'Review historical transfer',exact:true}).click();
   await page.getByText('Both current balances: unchanged.').waitFor();
 }
 await prepare(card,'61.23',['2025-02-11','2025-02-12'],['a','b']);
 await page.getByRole('button',{name:'Restore verified transfer',exact:true}).click();
 await page.getByRole('button',{name:'Cancel',exact:true}).click();assert.equal(applied,0);
 await page.getByRole('button',{name:'Restore verified transfer',exact:true}).click();
 await page.getByRole('button',{name:'Restore both legs',exact:true}).click();
 await page.getByText('Both historical principal legs restored; both current balances unchanged.').waitFor();
 assert.equal(applied,1);assert.deepEqual(await balances(),before);
 await page.getByRole('button',{name:'Reverse all legs'}).click();
 await page.getByRole('button',{name:'Reverse historical transfer',exact:true}).click();
 await page.getByText('Historical transfer reversed; both balances unchanged.').waitFor();
 assert.equal(reversed,1);assert.deepEqual(await balances(),before);
 await prepare(invest,'72.43',['2025-03-11','2025-03-12'],['c','d']);
 await page.getByRole('button',{name:'Restore verified transfer',exact:true}).click();
 await page.getByRole('button',{name:'Restore both legs',exact:true}).click();
 await page.getByText('Both historical principal legs restored; both current balances unchanged.').waitFor();
 assert.equal(applied,2);assert.deepEqual(await balances(),before);
 assert.equal(Number((await db.query('select count(*) n from investment_transactions')).rows[0].n),2);
 await page.getByRole('button',{name:'Reverse all legs'}).click();
 await page.getByRole('button',{name:'Reverse historical transfer',exact:true}).click();
 await page.getByText('Historical transfer reversed; both balances unchanged.').waitFor();
 assert.equal(reversed,2);assert.equal(Number((await db.query('select count(*) n from investment_transactions')).rows[0].n),0);
 assert.deepEqual(await balances(),before);
 await prepare(invest,'41.57',['2025-06-10','2025-06-10'],['e','f'],true);
 await page.getByText('Existing bank debit will be reclassified, not posted a second time.').waitFor();
 await page.getByRole('button',{name:'Restore verified transfer',exact:true}).click();
 await page.getByRole('button',{name:'Cancel',exact:true}).click();assert.equal(repaired,0);
 await page.getByRole('button',{name:'Restore verified transfer',exact:true}).click();
 await page.getByRole('button',{name:'Repair existing debit',exact:true}).click();
 await page.getByText('Existing debit repaired without a second charge; both current balances unchanged.').waitFor();
 assert.equal(repaired,1);assert.deepEqual(await balances(),before);
 assert.equal(Number((await db.query('select count(*) n from transactions')).rows[0].n),1);
 assert.equal((await db.query('select category from transactions where id=$1',[legacy])).rows[0].category,'Transfer');
 await page.getByRole('button',{name:'Reverse all legs'}).click();
 await page.getByRole('button',{name:'Reverse historical transfer',exact:true}).click();
 await page.getByText('Historical transfer reversed; both balances unchanged.').waitFor();
 assert.equal(reversed,3);assert.equal((await db.query('select category from transactions where id=$1',[legacy])).rows[0].category,'Savings & Investments');
 assert.equal(Number((await db.query('select count(*) n from investment_transactions')).rows[0].n),0);
 assert.deepEqual(await balances(),before);
 await page.getByRole('button',{name:'Switch fixture to restricted'}).click();
 assert.equal(await page.getByText('Restore verified historical transfer',{exact:true}).count(),0);
 console.log('PASS: actual transfer UI → confirmation → RPC → isolated real migration; bank/card and bank/investment; cancel, reverse, audit, role and balance invariant.');
}finally{await browser?.close();await server.close();await db.close()}
