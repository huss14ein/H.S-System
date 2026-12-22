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
CREATE TABLE public.investment_transactions(id uuid primary key,user_id uuid,account_id uuid,portfolio_id uuid,date text,type text,symbol text,quantity numeric,price numeric,total numeric,currency text,linked_cash_account_id uuid,note text,idempotency_key text,reconciliation_adjustment_id uuid,updated_at timestamptz default now(),unique(user_id,idempotency_key));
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
await db.exec(readFileSync('./supabase/migrations/20261222195900_reclassify_false_historical_transfer.sql','utf8'));
await db.exec(`SET ROLE authenticated; SET app.uid='${u}'`);

const fi='12121212-1212-1212-1212-121212121212',fb='13131313-1313-1313-1313-131313131313',fg='15151515-1515-1515-1515-151515151515';
await db.query("insert into investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency) values($1,$2,$3,$4,'2025-09-15','withdrawal','CASH',0,0,27.89,'SAR')",[fi,u,invest,pf]);
await db.query("insert into transactions(id,user_id,date,description,amount,type,\"accountId\",category,status,\"transferGroupId\",\"transferRole\") values($1,$2,'2025-09-15','Legacy false receipt',27.89,'income',$3,'Transfer','Approved',$4,'principal_in')",[fb,u,bank,fg]);
const balances=async()=> (await db.query('select id,balance from accounts order by id')).rows.map(r=>[r.id,Number(r.balance)]);
const originalBank=(await db.query("select to_jsonb(transactions)-'updated_at' snapshot from transactions where id=$1",[fb])).rows[0].snapshot;
const originalInv=(await db.query("select to_jsonb(investment_transactions)-'updated_at' snapshot from investment_transactions where id=$1",[fi])).rows[0].snapshot;
const before=await balances();
process.env.VITE_SUPABASE_URL='http://127.0.0.1:54321';
process.env.VITE_SUPABASE_ANON_KEY='synthetic-key-no-production';
const server=await createServer({configFile:false,plugins:[react()],server:{host:'127.0.0.1',port:5188,strictPort:true}});
await server.listen();
let browser,applied=0,reversed=0;
try{
 browser=await chromium.launch({executablePath:process.env.FINOVA_TEST_CHROMIUM||undefined,headless:true,args:['--no-sandbox']});
 const page=await browser.newPage();
 await page.route('http://127.0.0.1:54321/**',async route=>{
  const req=route.request(),url=new URL(req.url());
  const headers={'access-control-allow-origin':'*','access-control-allow-headers':'*','access-control-allow-methods':'GET,POST,OPTIONS','content-type':'application/json'};
  if(req.method()==='OPTIONS')return route.fulfill({status:204,headers});
  try{
   let result;
   if(url.pathname.endsWith('/rpc/reclassify_false_historical_transfer')){
    applied++; const p=req.postDataJSON();
    result=(await db.query('select public.reclassify_false_historical_transfer($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15,$16,$17,$18) AS result',
    [p.p_id,p.p_investment_id,p.p_bank_id,p.p_portfolio_id,p.p_investment_anchor,p.p_bank_anchor,p.p_investment_balance,p.p_bank_balance,p.p_investment_row,p.p_bank_row,p.p_investment_updated_at,p.p_bank_updated_at,p.p_original_date,p.p_amount,p.p_currency,p.p_broker_hash,p.p_bank_hash,p.p_reason])).rows[0].result;
   }else if(url.pathname.endsWith('/rpc/reverse_false_historical_transfer')){
    reversed++;result=(await db.query('select public.reverse_false_historical_transfer($1) AS result',[req.postDataJSON().p_id])).rows[0].result;
   }else if(url.pathname.endsWith('/investment_transactions')){
    const id=url.searchParams.get('id')?.replace(/^eq\./,'');assert.equal(id,fi);
    result=(await db.query('select id,date,type,total,currency,updated_at from investment_transactions where id=$1',[fi])).rows;
   }else if(url.pathname.endsWith('/transactions')){
    const id=url.searchParams.get('id')?.replace(/^eq\./,'');assert.equal(id,fb);
    result=(await db.query('select id,date::text,type,amount,category,updated_at from transactions where id=$1',[fb])).rows;
   }else if(url.pathname.endsWith('/historical_false_transfer_reclassifications')){
    result=(await db.query('select id,original_date,bank_basis_date,amount,currency,reversed_at from historical_false_transfer_reclassifications order by created_at desc')).rows;
   }else return route.fulfill({status:404,headers,body:'{"message":"Unsupported fixture route"}'});
   return route.fulfill({status:200,headers,body:JSON.stringify(result)});
  }catch(e){return route.fulfill({status:400,headers,body:JSON.stringify({message:String(e.message)})});}
 });
 await page.goto('http://127.0.0.1:5188/e2e/fixtures/false-historical-transfer.html');
 await page.getByText('Reclassify verified false historical transfer',{exact:true}).click();
 await page.getByLabel('Investment account',{exact:false}).selectOption(invest);
 await page.getByLabel('Bank account',{exact:false}).selectOption(bank);
 await page.getByLabel('Original recorded date',{exact:true}).fill('2025-09-15');
 await page.getByLabel('Recorded principal amount',{exact:true}).fill('27.89');
 await page.getByLabel('Original investment withdrawal',{exact:false}).selectOption(fi);
 await page.getByLabel('Original bank receipt',{exact:false}).selectOption(fb);
 await page.getByLabel('Broker statement evidence hash',{exact:true}).fill('7'.repeat(64));
 await page.getByLabel('Bank statement evidence hash',{exact:true}).fill('8'.repeat(64));
 await page.getByLabel('Verified reason',{exact:true}).fill('Independent statements prove prior balancing correction.');
 assert.equal(await page.getByRole('button',{name:'Review false transfer pair'}).isEnabled(),false);
 await page.getByRole('checkbox').check();
 await page.getByRole('button',{name:'Review false transfer pair'}).click();
 await page.getByText('Keep both original IDs. Current balances unchanged.').waitFor();
 await page.getByRole('button',{name:'Apply verified reclassification'}).click();
 await page.getByRole('button',{name:'Cancel',exact:true}).click();assert.equal(applied,0);
 await page.getByRole('button',{name:'Apply verified reclassification'}).click();
 await page.getByRole('button',{name:'Reclassify verified pair'}).click();
 await page.getByText('False transfer reclassified; both current balances unchanged.',{exact:true}).waitFor();
 assert.equal(applied,1);assert.deepEqual(await balances(),before);
 assert.equal((await db.query('select category from transactions where id=$1',[fb])).rows[0].category,'Reconciliation Adjustment');
 assert.match((await db.query('select note from investment_transactions where id=$1',[fi])).rows[0].note,/^reconciliation:historical_transfer_basis:/);
 await page.getByRole('button',{name:'Reverse false-transfer pair'}).click();
 await page.getByRole('button',{name:'Reverse reclassification'}).click();
 await page.getByText('Original pair restored; both current balances unchanged.',{exact:true}).waitFor();
 assert.equal(reversed,1);assert.deepEqual(await balances(),before);
 assert.deepEqual((await db.query("select to_jsonb(transactions)-'updated_at' snapshot from transactions where id=$1",[fb])).rows[0].snapshot,originalBank);
 assert.deepEqual((await db.query("select to_jsonb(investment_transactions)-'updated_at' snapshot from investment_transactions where id=$1",[fi])).rows[0].snapshot,originalInv);
 await page.getByRole('button',{name:'Switch fixture to restricted'}).click();
 assert.equal(await page.getByText('Reclassify verified false historical transfer',{exact:true}).count(),0);
 console.log('PASS: false-transfer UI, source confirmation gate, cancel/apply/reversal through actual isolated database RPC, balances and original IDs unchanged.');
}finally{await browser?.close();await server.close();await db.close();}

