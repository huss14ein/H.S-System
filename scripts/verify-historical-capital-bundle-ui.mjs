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
await db.exec(readFileSync('./supabase/migrations/20261222200700_atomic_historical_capital_bundle.sql','utf8'));
await db.exec(`SET ROLE authenticated; SET app.uid='${u}'`);

const snb='16161616-1616-1616-1616-161616161616',sAnchor='17171717-1717-1717-1717-171717171717';
const legacy='dddddddd-dddd-dddd-dddd-dddddddddddd',repairId='eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee';
const fi='12121212-1212-1212-1212-121212121212',fb='13131313-1313-1313-1313-131313131313',fa='14141414-1414-1414-1414-141414141414',fg='15151515-1515-1515-1515-151515151515',missing='18181818-1818-1818-1818-181818181818',bundle='19191919-1919-1919-1919-191919191919';
await db.query("insert into accounts(id,user_id,type,balance,currency,owner) values($1,$2,'Checking',0,'SAR',null)",[snb,u]);
await db.query("insert into reconciliation_adjustments(id,user_id,entity_type,entity_id,mechanism,status,reversed_by_adjustment_id,effective_date,actual_value) values($1,$2,'account',$3,'reconcile_balance','noop',null,(timezone('Asia/Riyadh',now()))::date,0)",[sAnchor,u,snb]);
const er=(await db.query("insert into transactions(id,user_id,date,description,amount,type,\"accountId\",category,status,\"budgetCategory\") values($1,$2,'2025-06-13','Legacy investment contribution',-41.57,'expense',$3,'Savings & Investments','Approved','Savings & Investments') returning to_jsonb(transactions) snapshot",[legacy,u,bank])).rows[0].snapshot;
const vi=(await db.query("insert into investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency) values($1,$2,$3,$4,'2025-09-15','withdrawal','CASH',0,0,27.89,'SAR') returning to_jsonb(investment_transactions) snapshot",[fi,u,invest,pf])).rows[0].snapshot;
const bt=(await db.query("insert into transactions(id,user_id,date,description,amount,type,\"accountId\",category,status,\"transferGroupId\",\"transferRole\") values($1,$2,'2025-09-15','Legacy false receipt',27.89,'income',$3,'Transfer','Approved',$4,'principal_in') returning to_jsonb(transactions) snapshot",[fb,u,bank,fg])).rows[0].snapshot;
const e={p_id:repairId,p_debit_account:bank,p_credit_account:invest,p_debit_anchor:bAnchor,p_credit_anchor:iAnchor,p_debit_balance:730.41,p_credit_balance:196.17,p_debit_date:'2025-06-10',p_credit_date:'2025-06-10',p_debit_source_hash:'e'.repeat(64),p_credit_source_hash:'f'.repeat(64),p_currency:'SAR',p_amount:41.57,p_investment_portfolio:pf,p_existing_debit_id:legacy,p_existing_updated_at:er.updated_at};
const m={p_id:missing,p_debit_account:snb,p_credit_account:invest,p_debit_anchor:sAnchor,p_credit_anchor:iAnchor,p_debit_balance:0,p_credit_balance:196.17,p_debit_date:'2025-08-12',p_credit_date:'2025-08-12',p_debit_source_hash:'1'.repeat(64),p_credit_source_hash:'2'.repeat(64),p_currency:'SAR',p_amount:11.22,p_investment_portfolio:pf};
const external=process.argv.includes('--external');
if(external)Object.assign(m,{p_debit_account:null,p_debit_anchor:null,p_debit_balance:null,p_external_source_kind:'external_personal_funds'});
const f={p_id:fa,p_investment_id:invest,p_bank_id:bank,p_portfolio_id:pf,p_investment_anchor:iAnchor,p_bank_anchor:bAnchor,p_investment_balance:196.17,p_bank_balance:730.41,p_investment_row:fi,p_bank_row:fb,p_investment_updated_at:vi.updated_at,p_bank_updated_at:bt.updated_at,p_original_date:'2025-09-15',p_amount:27.89,p_currency:'SAR',p_broker_hash:'7'.repeat(64),p_bank_hash:'8'.repeat(64),p_reason:'Independent statements prove this is a balance correction only.'};

const balances=async()=> (await db.query('select id,balance from accounts order by id')).rows.map(r=>[r.id,Number(r.balance)]);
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
   if(url.pathname.endsWith('/rpc/verified_bundle_capital')){
    const p=req.postDataJSON();result=(await db.query('select public.verified_bundle_capital($1,$2) AS result',[p.p_account,p.p_currency])).rows[0].result;
   }else if(url.pathname.endsWith('/rpc/apply_historical_capital_bundle')){
    applied++;const p=req.postDataJSON();result=(await db.query('select public.apply_historical_capital_bundle($1,$2,$3,$4::jsonb,$5::jsonb,$6::jsonb) AS result',[p.p_bundle_id,p.p_expected_before,p.p_expected_after,JSON.stringify(p.p_existing_debit),JSON.stringify(p.p_missing_transfer),JSON.stringify(p.p_false_transfer)])).rows[0].result;
   }else if(url.pathname.endsWith('/rpc/reverse_historical_capital_bundle')){
    reversed++;result=(await db.query('select public.reverse_historical_capital_bundle($1) AS result',[req.postDataJSON().p_bundle_id])).rows[0].result;
   }else if(url.pathname.endsWith('/historical_capital_correction_bundles')){
    result=(await db.query('select id,before_capital,after_capital,currency,reversed_at from historical_capital_correction_bundles order by created_at desc')).rows;
   }else return route.fulfill({status:404,headers,body:'{"message":"Unsupported fixture route"}'});
   return route.fulfill({status:200,headers,body:JSON.stringify(result)});
  }catch(e){return route.fulfill({status:400,headers,body:JSON.stringify({message:String(e.message)})});}
 });
 await page.goto('http://127.0.0.1:5188/e2e/fixtures/historical-capital-bundle.html');
 await page.getByText('Complete verified historical capital correction',{exact:true}).click();
 const json={p_expected_before:-27.89,p_expected_after:52.79,p_existing_debit:e,p_missing_transfer:m,p_false_transfer:f};
 await page.getByLabel('Verified complete correction plan (JSON)').fill(JSON.stringify({...json,p_expected_after:52.78}));
 assert.equal(await page.getByRole('button',{name:'Review complete capital correction'}).isEnabled(),false);
 await page.getByRole('checkbox').check();
 await page.getByRole('button',{name:'Review complete capital correction'}).click();
 await page.getByText('The full economic capital difference does not reconcile.',{exact:true}).waitFor();
 assert.equal(applied,0);
 await page.getByLabel('Verified complete correction plan (JSON)').fill(JSON.stringify(json));
 await page.getByRole('checkbox').check();
 await page.getByRole('button',{name:'Review complete capital correction'}).click();
 await page.getByText('All current account balances unchanged. One atomic operation.').waitFor();
 if(external)await page.getByText(/Verified external source \(no tracked debit\)/).waitFor();
 await page.getByRole('button',{name:'Apply reviewed capital bundle'}).click();
 await page.getByRole('button',{name:'Cancel',exact:true}).click();assert.equal(applied,0);
 await page.getByRole('button',{name:'Apply reviewed capital bundle'}).click();
 await page.getByRole('button',{name:'Apply complete correction',exact:true}).click();
 await page.getByText('Complete capital correction applied; all current account balances unchanged.',{exact:true}).waitFor();
 assert.equal(applied,1);assert.deepEqual(await balances(),before);
 assert.equal(Number((await db.query("select public.verified_bundle_capital($1,'SAR') cap",[invest])).rows[0].cap),52.79);
 await page.getByRole('button',{name:'Reverse complete bundle'}).click();
 await page.getByRole('button',{name:'Reverse complete correction',exact:true}).click();
 await page.getByText('Complete correction reversed; current cash unchanged.',{exact:true}).waitFor();
 assert.equal(reversed,1);assert.deepEqual(await balances(),before);
 assert.equal(Number((await db.query("select public.verified_bundle_capital($1,'SAR') cap",[invest])).rows[0].cap),-27.89);
 await page.getByRole('button',{name:'Switch fixture to restricted'}).click();
 assert.equal(await page.getByText('Complete verified historical capital correction',{exact:true}).count(),0);
 console.log('PASS: complete capital bundle UI rejects incomplete evidence; cancel, atomic apply/reverse via actual local database, exact capital and balances.');
}finally{await browser?.close();await server.close();await db.close();}

