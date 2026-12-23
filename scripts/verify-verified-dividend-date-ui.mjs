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

await db.exec(readFileSync('./supabase/migrations/20261223120100_verified_dividend_posting_dates.sql','utf8'));
await db.exec("alter table accounts add column name text default 'Synthetic Broker';alter table investment_portfolios add column name text default 'Synthetic Portfolio';");
const d1='10000000-1111-1111-1111-111111111111',d2='10000000-2222-2222-2222-222222222222',batch='10000000-3333-3333-3333-333333333333';
await db.exec("alter table investment_transactions add column created_at timestamptz default now();");
for(const [id,date,symbol,amount] of [[d1,'2023-04-14','TEST1',10.25],[d2,'2023-05-16','TEST2',2.125]]) await db.query("insert into investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency) values($1,$2,$3,$4,$5,'dividend',$6,0,0,$7,'USD')",[id,u,invest,pf,date,symbol,amount]);
const versions=(await db.query("select jsonb_object_agg(id::text,updated_at) versions from investment_transactions where type='dividend'")).rows[0].versions;
const evidence=[{id:d1,source_hash:'a'.repeat(64),old_date:'2023-04-14',posted_date:'2023-03-17',symbol:'TEST1',currency:'USD',amount:'10.25',source_amount_sar:'38.4375',source_fx:'3.75',expected_updated_at:versions[d1]},{id:d2,source_hash:'b'.repeat(64),old_date:'2023-05-16',posted_date:'2023-05-13',symbol:'TEST2',currency:'USD',amount:'2.125',source_amount_sar:'7.96875',source_fx:'3.75',expected_updated_at:versions[d2]}];
const snap=async()=>JSON.stringify((await db.query("select (select jsonb_agg(to_jsonb(x) order by id) from accounts x) accounts,(select jsonb_agg(to_jsonb(x) order by id) from investment_transactions x) ledger,(select count(*) from verified_dividend_date_corrections) audits")).rows[0]);
await db.exec("set role authenticated;set app.uid='"+u+"'");
const plan={p_batch:batch,p_account:invest,p_portfolio:pf,p_anchor:iAnchor,p_balance:'196.17',p_rows:evidence};
process.env.VITE_SUPABASE_URL='http://127.0.0.1:54321';
process.env.VITE_SUPABASE_ANON_KEY='synthetic-key-no-production';
const server=await createServer({configFile:false,plugins:[react()],server:{host:'127.0.0.1',port:5191,strictPort:true}});
await server.listen();let browser,applied=0,reads=0;
try{
 browser=await chromium.launch({executablePath:process.env.FINOVA_TEST_CHROMIUM||undefined,headless:true,args:['--no-sandbox']});
 const page=await browser.newPage({viewport:{width:375,height:812}});
 await page.route('http://127.0.0.1:54321/**',async route=>{
  const req=route.request(),url=new URL(req.url()),headers={'access-control-allow-origin':'*','access-control-allow-headers':'*','access-control-allow-methods':'GET,POST,OPTIONS','content-type':'application/json'};
  if(req.method()==='OPTIONS')return route.fulfill({status:204,headers});
  try{
   let result;
   if(url.pathname.endsWith('/rpc/apply_verified_dividend_posting_dates')){
    applied++;const p=req.postDataJSON();assert.deepEqual(p,plan);
    result=(await db.query('select public.apply_verified_dividend_posting_dates($1,$2,$3,$4,$5,$6::jsonb) r',[p.p_batch,p.p_account,p.p_portfolio,p.p_anchor,p.p_balance,JSON.stringify(p.p_rows)])).rows[0].r;
   }else{
    reads++;const table=url.pathname.split('/').at(-1);assert.ok(['accounts','investment_portfolios','reconciliation_adjustments','period_locks','investment_transactions'].includes(table));
    const columns=url.searchParams.get('select');assert.ok(['id','id,name','year_month'].includes(columns));
    const args=[],filters=[];
    for(const [key,value] of url.searchParams){
     if(key==='select')continue;
     assert.match(key,/^[a-z_]+$/);
     if(value==='is.null')filters.push(key+' is null');
     else if(value.startsWith('eq.')){args.push(value.slice(3));filters.push(key+'=$'+args.length);}
     else if(value.startsWith('in.(')&&value.endsWith(')')){
      const values=value.slice(4,-1).split(',');const refs=values.map(v=>{args.push(v);return '$'+args.length;});filters.push(key+' in ('+refs.join(',')+')');
     }else throw Error('Unexpected fixture query');
    }
    const rows=(await db.query('select '+columns+' from '+table+' where '+filters.join(' and '),args)).rows;
    result=table==='period_locks'?rows:(rows[0]??null);
    // Current Supabase maybeSingle GET requests JSON arrays and converts locally.
    if(table!=='period_locks'&&!(req.headers()['accept']??'').includes('vnd.pgrst.object'))result=rows;
   }
   await route.fulfill({status:200,headers,body:JSON.stringify(result)});
  }catch(e){await route.fulfill({status:400,headers,body:JSON.stringify({message:String(e.message)})});}
 });
 await page.goto('http://127.0.0.1:5191/e2e/fixtures/verified-dividend-date.html');
 await page.getByText('Correct verified dividend posting dates',{exact:true}).click();
 const upload=async p=>page.locator('input[type=file]').setInputFiles({name:'reviewed-plan.json',mimeType:'application/json',buffer:Buffer.from(JSON.stringify(p))});
 await upload({...plan,p_balance:196.17});
 await page.getByText('Expected a complete reviewed dividend date-only JSON plan',{exact:false}).waitFor();assert.equal(applied,0);
 await upload({...plan,p_rows:[{...evidence[0],expected_updated_at:'2023-01-01T00:00:00Z'},evidence[1]]});
 await page.getByRole('checkbox').check();
 await page.getByRole('button',{name:'Preview exact dividend dates'}).click();
 await page.getByText('Exact current ledger row mismatch: TEST1.',{exact:false}).waitFor();assert.equal(applied,0);
 await upload(plan);await page.getByRole('checkbox').check();
 await page.getByRole('button',{name:'Preview exact dividend dates'}).click();
 await page.getByText('Read-only preview passed.',{exact:false}).waitFor();assert.ok(reads>=10);assert.equal(applied,0);
 await page.getByRole('button',{name:'Apply reviewed date corrections'}).click();
 await page.getByRole('button',{name:'Cancel',exact:true}).click();assert.equal(applied,0);
 await db.query("update investment_transactions set total=11 where id=$1",[d2]);
 await page.getByRole('button',{name:'Apply reviewed date corrections'}).click();
 await page.getByRole('button',{name:'Apply exact dividend dates',exact:true}).click();
 await page.getByText('Dividend changed or already carries a historical linkage.',{exact:false}).waitFor();assert.equal(applied,1);
 assert.equal((await db.query("select date from investment_transactions where id=$1",[d1])).rows[0].date,evidence[0].old_date);
 await db.query("update investment_transactions set total=2.125 where id=$1",[d2]);
 await page.getByRole('button',{name:'Apply reviewed date corrections'}).click();
 await page.getByRole('button',{name:'Apply exact dividend dates',exact:true}).click();
 await page.getByText('Verified dividend dates corrected. Cash, capital and holdings unchanged.',{exact:true}).waitFor();assert.equal(applied,2);
 assert.equal((await db.query("select balance::text b from accounts where id=$1",[invest])).rows[0].b,'196.17');
 const amounts=(await db.query("select date,total::text from investment_transactions where id in ($1,$2) order by id",[d1,d2])).rows;
 assert.deepEqual(amounts.map(x=>x.date),evidence.map(x=>x.posted_date));assert.deepEqual(amounts.map(x=>x.total),evidence.map(x=>x.amount));
 await page.getByRole('button',{name:'Switch fixture to restricted'}).click();
 assert.equal(await page.getByText('Correct verified dividend posting dates',{exact:true}).count(),0);
 console.log('PASS real date-only UI -> exact owner-scoped read preview -> explicit confirmation -> actual PGlite RPC; stale/invalid/cancel blocked, no rounding, cash unchanged, restricted user hidden.');
}finally{await browser?.close();await server.close();await db.close();}
