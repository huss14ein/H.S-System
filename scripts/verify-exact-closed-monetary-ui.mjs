import {chromium} from '@playwright/test';
import {createServer} from 'vite';
import react from '@vitejs/plugin-react';
import {PGlite} from '@electric-sql/pglite';
import {readFileSync} from 'node:fs';
import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import {build} from 'esbuild';
const compiled=await build({entryPoints:['services/exactHistoricalSettlement.ts'],bundle:true,platform:'node',format:'esm',write:false});
const {projectExactHistoricalSettlement}=await import('data:text/javascript;base64,'+Buffer.from(compiled.outputFiles[0].contents).toString('base64'));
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
CREATE TABLE public.broker_statement_snapshots(id uuid primary key,user_id uuid,account_id uuid,portfolio_id uuid,as_of_date date,capital numeric,cash numeric,market_value numeric);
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
INSERT INTO public.broker_statement_snapshots VALUES(gen_random_uuid(),'${u}','${invest}','${pf}','2025-01-05',780.125,196.17,650.132);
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
await db.exec("alter table public.investment_cost_lots add column source_corporate_action_id uuid;");
await db.exec(readFileSync('./supabase/migrations/20261223152000_exact_closed_monetary_correction.sql','utf8'));
const id=n=>'20000000-0000-0000-0000-'+String(n).padStart(12,'0');
for(const [symbol,base,hash1,hash2] of [['FIXA',10,'a','b'],['FIXB',20,'c','d']]){
 await db.query("insert into holdings values($1,$2,$3,$4,0,0,0,0,1.11,0)",[id(base+1),u,pf,symbol]);
 await db.query("insert into investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency,linked_cash_account_id) values($1,$2,$3,$4,'2023-05-02','buy',$5,1,10,10,'USD',$6),($7,$2,$3,$4,'2023-05-03','sell',$5,1,10,10,'USD',$6)",[id(base+2),u,invest,pf,symbol,bank,id(base+3)]);
 await db.query("insert into investment_cost_lots(id,user_id,portfolio_id,symbol,market,acquisition_date,quantity_remaining,cost_per_share,book_currency,source_transaction_id) values($1,$2,$3,$4,'US','2023-05-02',1,10.005,'USD',$5)",[id(base+4),u,pf,symbol,id(base+2)]);
}
const plans=[];
for(const [symbol,base,h1,h2] of [['FIXA',10,'a','b'],['FIXB',20,'c','d']]){
 const buy=id(base+2),sell=id(base+3);
 const versions=(await db.query("select jsonb_object_agg(id::text,updated_at) v from investment_transactions where symbol=$1",[symbol])).rows[0].v;
 plans.push({id:id(base+5),account_id:invest,portfolio_id:pf,anchor_id:iAnchor,expected_cash:'196.17',symbol,
 events:[{id:buy,trade_date:'2023-05-02',trade_time:'09:00:00',rank:0,type:'buy',quantity:'1',price:'10.005',cash_sar:'37.51875',source_hash:h1.repeat(64)},{id:sell,trade_date:'2023-05-03',trade_time:'09:00:00',rank:0,type:'sell',quantity:'1',price:'10',cash_sar:'37.500001',source_hash:h2.repeat(64)}],
 expected_versions:versions,reference_fx:'3.75',statement_evidence_hash:'e'.repeat(64),prior_audit_id:null,
 expected_changes:[{id:buy,old_price:'10',old_gross:'10',new_price:'10.005',new_gross:'10.005'}],expected_lots:[{id:id(base+4),source_transaction_id:buy,quantity_remaining:'1',cost_per_share:'10.005',acquisition_date:'2023-05-02'}],expected_old_realized:'1.11'});
}
await db.exec("set role authenticated;set app.uid='"+u+"'");
const snap=async()=>JSON.stringify((await db.query("select (select jsonb_agg(to_jsonb(t)-'updated_at' order by id) from investment_transactions t where user_id=auth.uid()) trades,(select jsonb_agg(to_jsonb(h) order by id) from holdings h where user_id=auth.uid()) holdings,(select jsonb_agg(to_jsonb(l) order by id) from investment_cost_lots l where user_id=auth.uid()) lots,(select jsonb_agg(to_jsonb(a) order by id) from accounts a where user_id=auth.uid()) accounts")).rows[0]);
const before=await snap(),batch=id(99),reversal=id(100);

process.env.VITE_SUPABASE_URL='http://127.0.0.1:54321';process.env.VITE_SUPABASE_ANON_KEY='fixture-key-no-production';
const server=await createServer({configFile:false,plugins:[react()],server:{host:'127.0.0.1',port:5197,strictPort:true}});
await server.listen();let browser,previews=0,writes=0,revPreviews=0,reversals=0;
const reviewed={batch_id:batch,plans},undo={batch_id:batch,reversal_id:reversal,anchor_id:iAnchor,expected_cash:'196.17',expected_symbols:['FIXA','FIXB']};
try{
 browser=await chromium.launch({executablePath:process.env.FINOVA_TEST_CHROMIUM||undefined,headless:true,args:['--no-sandbox']});const page=await browser.newPage({viewport:{width:375,height:812}});
 await page.route('http://127.0.0.1:54321/**',async route=>{
  const req=route.request(),url=new URL(req.url()),headers={'access-control-allow-origin':'*','access-control-allow-headers':'*','access-control-allow-methods':'GET,POST,OPTIONS','content-type':'application/json'};
  if(req.method()==='OPTIONS')return route.fulfill({status:204,headers});
  try{
   const payload=req.postDataJSON(),fn=url.pathname.split('/').pop();let result;
   if(fn==='preview_exact_closed_monetary_batch'||fn==='apply_exact_closed_monetary_batch'){
    if(fn.startsWith('preview'))previews++;else{writes++;assert.equal(payload.p_batch,batch);assert.deepEqual(payload.p_plans,plans);}
    result=(await db.query('select public.'+fn+'($1,$2::jsonb) r',[payload.p_batch,JSON.stringify(payload.p_plans)])).rows[0].r;
   }else if(fn==='preview_reverse_exact_closed_monetary_batch'||fn==='reverse_exact_closed_monetary_batch'){
    if(fn.startsWith('preview'))revPreviews++;else reversals++;
    assert.equal(payload.p_original_batch,batch);assert.equal(payload.p_reversal,reversal);assert.equal(payload.p_balance,'196.17');
    result=(await db.query('select public.'+fn+'($1,$2,$3,$4) r',[payload.p_reversal,payload.p_original_batch,payload.p_anchor,payload.p_balance])).rows[0].r;
   }else if(fn==='read_exact_execution_evidence_scope'){assert.equal(payload.p_portfolio,pf);result=(await db.query('select public.read_exact_execution_evidence_scope($1) r',[pf])).rows[0].r;}
   else throw Error('Synthetic route not configured');
   await route.fulfill({status:200,headers,body:JSON.stringify(result)});
  }catch(e){await route.fulfill({status:400,headers,body:JSON.stringify({message:String(e.message)})});}
 });
 await page.goto('http://127.0.0.1:5197/e2e/fixtures/exact-closed-monetary.html');
 await page.getByText('Correct independently verified closed trades',{exact:true}).click();
 const upload=async(n,p)=>page.locator('input[type=file]').nth(n).setInputFiles({name:'reviewed.json',mimeType:'application/json',buffer:Buffer.from(JSON.stringify(p))});
 await upload(0,{...reviewed,plans:[plans[0],{...plans[1],expected_lots:[]}]});await page.getByRole('checkbox').check();await page.getByRole('button',{name:'Preview exact closed correction'}).click();await page.getByText('Lot scope changed.',{exact:false}).waitFor();
 assert.equal(previews,1);assert.equal(writes,0);assert.equal(await snap(),before);
 await upload(0,reviewed);await page.getByRole('checkbox').check();await page.getByRole('button',{name:'Preview exact closed correction'}).click();await page.getByText('Exact source and current ledger reviewed. No data changed.',{exact:true}).waitFor();
 assert.equal(previews,2);assert.equal(await snap(),before);assert.equal(writes,0);
 await page.setViewportSize({width:390,height:844});assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth<=window.innerWidth),true);
 await page.setViewportSize({width:375,height:812});assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth<=window.innerWidth),true);
 await page.getByRole('button',{name:'Apply reviewed exact closed correction'}).click();await page.getByRole('button',{name:'Cancel',exact:true}).click();assert.equal(writes,0);
 await page.getByRole('button',{name:'Apply reviewed exact closed correction'}).click();await page.getByRole('button',{name:'Apply exact monetary correction',exact:true}).click();await page.getByText('Verified closed correction applied.',{exact:false}).waitFor();
 assert.equal(writes,1);const after=JSON.parse(await snap()),old=JSON.parse(before);assert.deepEqual(after.accounts,old.accounts);assert.equal(after.trades.length,old.trades.length);assert.ok(after.lots.every(l=>l.quantity_remaining===0));
 const panel=page.locator('[aria-label="Independently verified gross realized audit"]');await panel.locator('select').selectOption(pf);await panel.getByRole('button',{name:'Read exact verified history'}).click();await panel.getByText('Verified gross scope: 2 of 2 symbols.',{exact:false}).waitFor();await panel.getByText('Verified gross subtotal: USD -0.01',{exact:true}).waitFor();
 await upload(1,undo);await page.getByRole('checkbox').check();await page.getByRole('button',{name:'Preview exact closed reversal'}).click();await page.getByText('Reviewed exact reversal matches corrected state. No data changed.',{exact:true}).waitFor();
 assert.equal(revPreviews,1);assert.equal(reversals,0);assert.deepEqual(JSON.parse(await snap()),after);
 await page.getByRole('button',{name:'Apply reviewed exact closed reversal'}).click();await page.getByRole('button',{name:'Cancel',exact:true}).click();assert.equal(reversals,0);
 await page.getByRole('button',{name:'Apply reviewed exact closed reversal'}).click();await page.getByRole('button',{name:'Reverse exact closed correction',exact:true}).click();await page.getByText('Exact reviewed reversal applied;', {exact:false}).waitFor();assert.equal(reversals,1);assert.equal(await snap(),before);
 await page.getByRole('button',{name:'Switch role'}).click();assert.equal(await page.getByText('Correct independently verified closed trades',{exact:true}).count(),0);
 console.log('PASS actual 375/390px closed monetary correction UI through in-memory PGlite: stale/missing lot preview blocks, no preview or cancel mutation, exact apply/canonical report, separate preview and reversal, restored fields, restricted hidden.');
}finally{await browser?.close();await server.close();await db.close();}
