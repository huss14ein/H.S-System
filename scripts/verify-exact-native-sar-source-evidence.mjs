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
const id=n=>'10000000-0000-0000-0000-'+String(n).padStart(12,'0');
const events=[
 {id:id(1),trade_date:'2025-03-10',trade_time:'09:00:00',rank:0,type:'buy',quantity:'2',price:'9.125',cash_sar:'18.25',source_hash:'a'.repeat(64)},
 {id:id(2),trade_date:'2025-03-11',trade_time:'09:00:00',rank:0,type:'sell',quantity:'2',price:'11.25',cash_sar:'22.50',source_hash:'b'.repeat(64)}
];
const old=(await db.query("select public.preview_exact_execution_evidence($1::jsonb,'3.75') r",[JSON.stringify(events)])).rows[0].r;
await db.exec(readFileSync("./supabase/migrations/20261223161000_exact_equivalent_group_source_evidence.sql","utf8"));
await db.exec(readFileSync('./supabase/migrations/20261223161100_exact_native_sar_source_evidence.sql','utf8'));
assert.deepEqual((await db.query("select public.preview_exact_execution_evidence($1::jsonb,'3.75') r",[JSON.stringify(events)])).rows[0].r,old,'old USD kernel output unchanged');
const summary=(await db.query("select public.preview_exact_source_currency_evidence($1::jsonb,'1','SAR') r",[JSON.stringify(events)])).rows[0].r;
assert.equal(summary.fifo_realized_exact_sar,'4.250');assert.equal(summary.fifo_realized_exact_usd,undefined);assert.equal(summary.reference_kind,'same_native_currency_no_fx');assert.equal(summary.unclassified_difference_sar,'0.000');
await assert.rejects(db.query("select public.preview_exact_source_currency_evidence($1::jsonb,'3.75','SAR')",[JSON.stringify(events)]),/native currency basis/);
await db.query("insert into holdings values($1,$2,$3,'9988',0,0,0,0,999,null)",[id(3),u,pf]);
for(let i=0;i<2;i++)await db.query("insert into investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency) values($1,$2,$3,$4,$5,$6,'9988',2,4,8,'USD')",[id(10+i),u,invest,pf,events[i].trade_date,events[i].type]);
const expected_versions=(await db.query("select jsonb_object_agg(id::text,updated_at) versions from investment_transactions where symbol='9988'")).rows[0].versions;
const plan={id:id(5),account_id:invest,portfolio_id:pf,symbol:'9988',isin:'SA00SYNTH001',venue:'SAUDI_EXCHANGE',price_currency:'SAR',cash_currency:'SAR',anchor_id:iAnchor,expected_cash:'196.17',expected_versions,statement_hash:'1'.repeat(64),identity_hash:'2'.repeat(64),events,legacy_links:events.map((e,i)=>({source_id:e.id,legacy_id:id(10+i)}))};
const snap=async()=>JSON.stringify((await db.query("select (select jsonb_agg(to_jsonb(x) order by id) from accounts x) accounts,(select jsonb_agg(to_jsonb(x) order by id) from investment_transactions x) ledger,(select jsonb_agg(to_jsonb(x) order by id) from holdings x) holdings,(select jsonb_agg(to_jsonb(x) order by id) from investment_cost_lots x) lots")).rows[0]);
// Compose both source contracts in one owner/account/portfolio. Group USD
// gross remains the only USD subtotal; native SAR source cannot enter it.
const ge=[{id:id(101),trade_date:'2025-03-10',trade_time:'09:00:00',rank:0,type:'buy',quantity:'1',price:'1.25',cash_sar:'4.6875',source_hash:'c'.repeat(64)},{id:id(102),trade_date:'2025-03-10',trade_time:'09:00:01',rank:1,type:'buy',quantity:'1',price:'1.25',cash_sar:'4.6875',source_hash:'d'.repeat(64)},{id:id(103),trade_date:'2025-03-11',trade_time:'09:00:00',rank:0,type:'sell',quantity:'2',price:'2',cash_sar:'15',source_hash:'e'.repeat(64)}];
await db.query("insert into holdings values($1,$2,$3,'GROUPUSD',0,0,0,0,999,null)",[id(110),u,pf]);
for(let i=0;i<ge.length;i++)await db.query("insert into investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency) values($1,$2,$3,$4,$5,$6,'GROUPUSD',$7,$8,$9,'USD')",[id(120+i),u,invest,pf,ge[i].trade_date,ge[i].type,ge[i].quantity,ge[i].price,i===2?'4':'1.25']);
const gv=(await db.query("select jsonb_object_agg(id::text,updated_at) versions from investment_transactions where symbol='GROUPUSD'")).rows[0].versions;
const gp={id:id(130),account_id:invest,portfolio_id:pf,symbol:'GROUPUSD',anchor_id:iAnchor,expected_cash:'196.17',expected_versions:gv,statement_evidence_hash:'1'.repeat(64),reference_fx:'3.75',events:ge,groups:[{id:id(131),source_ids:[ge[0].id,ge[1].id],legacy_ids:[id(120),id(121)]},{id:id(132),source_ids:[ge[2].id],legacy_ids:[id(122)]}]};
await db.exec("set app.uid='"+u+"';set role authenticated");
assert.equal((await db.query("select public.commit_exact_equivalent_group_batch($1::jsonb) r",[JSON.stringify([gp])])).rows[0].r.financial_fingerprint_unchanged,true);
await db.exec('reset role');
const orig=await snap();
const write=async(p)=>(await db.query('select public.commit_exact_native_sar_source_evidence($1::jsonb) r',[JSON.stringify(p)])).rows[0].r;
const read=async()=>(await db.query('select public.read_exact_execution_evidence_scope($1) r',[pf])).rows[0].r;
await db.exec("set app.uid='"+u+"';set role authenticated");
await assert.rejects(write({...plan,price_currency:'USD'}),/native SAR scope/);
await assert.rejects(write({...plan,expected_versions:{}}),/versions changed/);
await assert.rejects(write({...plan,events:[{...events[0],source_hash:ge[0].source_hash},events[1]]}),/already committed to equivalent group/);
const preview=async(p)=>(await db.query('select public.preview_exact_native_sar_source_evidence($1::jsonb) r',[JSON.stringify(p)])).rows[0].r;
assert.equal((await preview(plan)).financial_fingerprint_unchanged,true);assert.equal(Number((await db.query('select count(*) n from exact_native_sar_source_evidence')).rows[0].n),0);
if(process.env.FINOVA_TEST_CHROMIUM){
 const {chromium}=await import('@playwright/test'),{createServer}=await import('vite'),{default:react}=await import('@vitejs/plugin-react');
 process.env.VITE_SUPABASE_URL='http://127.0.0.1:54321';process.env.VITE_SUPABASE_ANON_KEY='synthetic-key-no-production';
 const server=await createServer({configFile:false,plugins:[react()],server:{host:'127.0.0.1',port:5199,strictPort:true}});let browser;let commits=0,revokes=0;
 try{
  await server.listen();browser=await chromium.launch({executablePath:process.env.FINOVA_TEST_CHROMIUM,headless:true,args:['--no-sandbox']});
  const page=await browser.newPage({viewport:{width:390,height:844}});
  await page.route('http://127.0.0.1:54321/**',async route=>{
   const headers={'access-control-allow-origin':'*','access-control-allow-headers':'*','access-control-allow-methods':'POST,OPTIONS','content-type':'application/json'};
   if(route.request().method()==='OPTIONS')return route.fulfill({status:204,headers});
   const url=route.request().url(),payload=route.request().postDataJSON();
   try{
    let data;
    if(url.endsWith('/rpc/read_exact_execution_evidence_scope')){assert.equal(payload.p_portfolio,pf);data=await read();}
    else if(url.endsWith('/rpc/list_exact_native_sar_source_evidence'))data=(await db.query('select public.list_exact_native_sar_source_evidence() r')).rows[0].r;
    else if(url.endsWith('/rpc/preview_exact_native_sar_source_evidence'))data=await preview(payload.p);
    else if(url.endsWith('/rpc/commit_exact_native_sar_source_evidence')){commits++;data=await write(payload.p);}
    else if(url.endsWith('/rpc/revoke_exact_native_sar_source_evidence')){revokes++;data=(await db.query('select public.revoke_exact_native_sar_source_evidence($1,$2) r',[payload.p_commit,payload.p_reason])).rows[0].r;}
    else throw Error('Unknown synthetic route.');
    await route.fulfill({status:200,headers,body:JSON.stringify(data)});
   }catch(e){await route.fulfill({status:400,headers,body:JSON.stringify({message:String(e.message)})});}
  });
  await page.goto('http://127.0.0.1:5199/e2e/fixtures/exact-execution-evidence.html');
  const source=page.locator('details').filter({has:page.getByText('Commit native SAR execution evidence',{exact:true})});
  await source.locator('summary').click();await source.locator('input[type=file]').setInputFiles({name:'reviewed-native.json',mimeType:'application/json',buffer:Buffer.from(JSON.stringify(plan))});await source.getByRole('checkbox').check();
  await source.getByRole('button',{name:'Preview native SAR evidence'}).click();await source.getByText('Native SAR source reviewed; no financial rows changed.',{exact:true}).waitFor();assert.equal(commits,0);
  await source.getByRole('button',{name:'Commit reviewed native evidence'}).click();await page.getByRole('button',{name:'Cancel',exact:true}).click();assert.equal(commits,0);
  await source.getByRole('button',{name:'Commit reviewed native evidence'}).click();await page.getByRole('button',{name:'Commit native SAR source evidence',exact:true}).click();
  await source.getByText('Native SAR source evidence committed; financial fingerprint unchanged.',{exact:true}).waitFor();assert.equal(commits,1);
  const panel=page.locator('[aria-label="Independently verified gross realized audit"]');
  await panel.locator('select').selectOption(pf);await panel.getByRole('button',{name:'Read exact verified history'}).click();
  await panel.getByText('Verified gross scope: 1 of 2 symbols.',{exact:false}).waitFor();
  await panel.getByText('Verified gross subtotal: USD 1.50',{exact:true}).waitFor();
  await panel.getByText('9988: SAR 4.250 (source only)',{exact:true}).click();
  await panel.getByText('Exact gross FIFO (SAR): 4.250',{exact:true}).waitFor();
  assert.equal((await write(plan)).already_recorded,true);
  await source.getByLabel('Reason for native revocation').fill('Recheck source basis');
  await source.getByRole('button',{name:'Revoke 9988 native source claim'}).click();await page.getByRole('button',{name:'Cancel',exact:true}).click();assert.equal(revokes,0);
  await source.getByRole('button',{name:'Revoke 9988 native source claim'}).click();await page.getByRole('button',{name:'Revoke native SAR source evidence',exact:true}).click();await source.getByText('Native SAR source claim revoked; original evidence retained.',{exact:true}).waitFor();assert.equal(revokes,1);
  await page.getByRole('button',{name:'Switch role'}).click();assert.equal(await page.getByText('Commit native SAR execution evidence',{exact:true}).count(),0);
  console.log('PASS actual 390px native preview/cancel/commit/read/cancel/revoke; not USD aggregate');
 }finally{await browser?.close();await server.close();}
}else{assert.equal((await write(plan)).currency,'SAR');assert.equal((await write(plan)).already_recorded,true);const r=await read();assert.equal(r.symbols.find(x=>x.symbol==='9988').nativeSarSource.grossFifoSar,'4.250');assert.equal(buildExactVerifiedRealizedProjection(r).verifiedCount,1);}
await db.exec('reset role');assert.equal(await snap(),orig);
await db.exec("set app.uid='"+v+"';set role authenticated");await assert.rejects(write(plan),/Admin required/);assert.equal(Number((await db.query('select count(*) n from exact_native_sar_source_evidence')).rows[0].n),0);
await db.exec("reset role;set app.uid='"+u+"'");
await db.query('update investment_transactions set total=9 where id=$1',[id(10)]);
await db.exec('set role authenticated');assert.equal((await read()).symbols.find(x=>x.symbol==='9988').nativeSarSource,undefined);
const revoke=async(reason)=>(await db.query('select public.revoke_exact_native_sar_source_evidence($1,$2) r',[plan.id,reason])).rows[0].r;
assert.equal(await revoke('Recheck source basis'),true);await assert.rejects(revoke('Conflicting reason'),/Conflicting immutable revocation/);
assert.equal(Number((await db.query('select count(*) n from exact_native_sar_source_evidence')).rows[0].n),1);
await db.close();console.log('PASS native SAR evidence, no USD aggregation or conversion or ledger changes');
