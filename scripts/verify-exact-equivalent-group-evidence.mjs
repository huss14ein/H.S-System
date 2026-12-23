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
await db.exec(readFileSync('./supabase/migrations/20261223161000_exact_equivalent_group_source_evidence.sql','utf8'));
await db.exec(readFileSync("./supabase/migrations/20261223161100_exact_native_sar_source_evidence.sql","utf8"));
const id=n=>'10000000-0000-0000-0000-'+String(n).padStart(12,'0');
const make=async(sym,base,mismatch=false)=>{
 await db.query("insert into holdings values($1,$2,$3,$4,0,0,0,0,999,null)",[id(base),u,pf,sym]);
 const events=[],groups=[];
 for(let i=0;i<3;i++){
  const buy=i<2,eid=id(base+10+i),lid=id(base+20+i),date='2025-03-10';
  const quantity=buy?'2':'4',price=buy?'7.125':'8',cash=buy?'53.4375':'120',total=buy?'14.25':'32';
  events.push({id:eid,trade_date:date,trade_time:'09:00:0'+i,rank:i,type:buy?'buy':'sell',quantity,price,cash_sar:cash,source_hash:(base+i).toString(16).padStart(64,'0')});
  await db.query("insert into investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency) values($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,'USD')",[lid,u,invest,pf,!buy&&mismatch?'2025-03-11':date,buy?'buy':'sell',sym,quantity,price,total]);
 }
 groups.push({id:id(base+30),source_ids:[events[0].id,events[1].id],legacy_ids:[id(base+20),id(base+21)]},{id:id(base+31),source_ids:[events[2].id],legacy_ids:[id(base+22)]});
 const expected_versions=(await db.query("select jsonb_object_agg(id::text,updated_at) versions from investment_transactions where symbol=$1",[sym])).rows[0].versions;
 return {id:id(base+40),account_id:invest,portfolio_id:pf,symbol:sym,anchor_id:iAnchor,expected_cash:'196.17',expected_versions,statement_evidence_hash:'1'.repeat(64),reference_fx:'3.75',events,groups};
};
const a=await make('SYNTHA',100),b=await make('SYNTHB',200,true);
const snap=async()=>JSON.stringify((await db.query("select (select jsonb_agg(to_jsonb(x) order by id) from accounts x) accounts,(select jsonb_agg(to_jsonb(x) order by id) from investment_transactions x) ledger,(select jsonb_agg(to_jsonb(x) order by id) from holdings x) holdings,(select jsonb_agg(to_jsonb(x) order by id) from investment_cost_lots x) lots")).rows[0]);
const original=await snap();
const write=async(p)=>(await db.query('select public.commit_exact_equivalent_group_evidence($1::jsonb) r',[JSON.stringify(p)])).rows[0].r;
const read=async()=>(await db.query('select public.read_exact_execution_evidence_scope($1) r',[pf])).rows[0].r;
await db.exec("set app.uid='"+u+"';set role authenticated");
await assert.rejects(write({...a,expected_versions:{}}),/versions changed/);
await assert.rejects(write({...a,groups:[{...a.groups[0],legacy_ids:[a.groups[0].legacy_ids[0]]},a.groups[1]]}),/multiplicity mismatch/);
const previewBatch=async(plans)=>(await db.query('select public.preview_exact_equivalent_group_batch($1::jsonb) r',[JSON.stringify(plans)])).rows[0].r;
const commitBatch=async(plans)=>(await db.query('select public.commit_exact_equivalent_group_batch($1::jsonb) r',[JSON.stringify(plans)])).rows[0].r;
await assert.rejects(commitBatch([a,{...b,expected_versions:{}}]),/versions changed/);
assert.equal(Number((await db.query('select count(*) n from exact_equivalent_group_commits')).rows[0].n),0);
assert.equal((await previewBatch([a,b])).financial_fingerprint_unchanged,true);
assert.equal(Number((await db.query('select count(*) n from exact_equivalent_group_commits')).rows[0].n),0);
if(process.env.FINOVA_TEST_CHROMIUM){
 const {chromium}=await import('@playwright/test'),{createServer}=await import('vite'),{default:react}=await import('@vitejs/plugin-react');
 process.env.VITE_SUPABASE_URL='http://127.0.0.1:54321';process.env.VITE_SUPABASE_ANON_KEY='synthetic-key-no-production';
 const server=await createServer({configFile:false,plugins:[react()],server:{host:'127.0.0.1',port:5198,strictPort:true}});let browser;let commits=0,revokes=0;
 try{
  await server.listen();browser=await chromium.launch({executablePath:process.env.FINOVA_TEST_CHROMIUM,headless:true,args:['--no-sandbox']});
  const page=await browser.newPage({viewport:{width:375,height:812}});
  await page.route('http://127.0.0.1:54321/**',async route=>{
   const headers={'access-control-allow-origin':'*','access-control-allow-headers':'*','access-control-allow-methods':'POST,OPTIONS','content-type':'application/json'};
   if(route.request().method()==='OPTIONS')return route.fulfill({status:204,headers});
   const url=route.request().url(),payload=route.request().postDataJSON();
   try{
    let data;
    if(url.endsWith('/rpc/read_exact_execution_evidence_scope')){assert.equal(payload.p_portfolio,pf);data=await read();}
    else if(url.endsWith('/rpc/list_exact_equivalent_group_evidence'))data=(await db.query('select public.list_exact_equivalent_group_evidence() r')).rows[0].r;
    else if(url.endsWith('/rpc/preview_exact_equivalent_group_batch'))data=await previewBatch(payload.p_plans);
    else if(url.endsWith('/rpc/commit_exact_equivalent_group_batch')){commits++;data=await commitBatch(payload.p_plans);}
    else if(url.endsWith('/rpc/revoke_exact_equivalent_group_evidence')){revokes++;data=(await db.query('select public.revoke_exact_equivalent_group_evidence($1,$2) r',[payload.p_commit,payload.p_reason])).rows[0].r;}
    else throw Error('Unknown synthetic route.');
    await route.fulfill({status:200,headers,body:JSON.stringify(data)});
   }catch(e){await route.fulfill({status:400,headers,body:JSON.stringify({message:String(e.message)})});}
  });
  await page.goto('http://127.0.0.1:5198/e2e/fixtures/exact-execution-evidence.html');
  const group=page.locator('details').filter({has:page.getByText('Commit equivalent execution-group evidence',{exact:true})});
  await group.locator('summary').click();
  await group.locator('input[type=file]').setInputFiles({name:'reviewed.json',mimeType:'application/json',buffer:Buffer.from(JSON.stringify([a,b]))});
  await group.getByRole('checkbox').check();
  await group.getByRole('button',{name:'Preview equivalent group evidence'}).click();
  await group.getByText('Reviewed complete group evidence. No financial rows changed.',{exact:true}).waitFor();
  assert.equal(commits,0);
  await group.getByRole('button',{name:'Commit reviewed group evidence'}).click();
  await page.getByRole('button',{name:'Cancel',exact:true}).click();assert.equal(commits,0);
  await group.getByRole('button',{name:'Commit reviewed group evidence'}).click();
  await page.getByRole('button',{name:'Commit exact group evidence',exact:true}).click();
  await group.getByText('Exact group evidence committed; financial fingerprint unchanged. Read exact history again.',{exact:true}).waitFor();assert.equal(commits,1);
  const panel=page.locator('[aria-label="Independently verified gross realized audit"]');
  await panel.locator('select').selectOption(pf);await panel.getByRole('button',{name:'Read exact verified history'}).click();
  await panel.getByText('Verified gross scope: 1 of 2 symbols.',{exact:false}).waitFor();
  await panel.getByText('Verified gross subtotal: USD 3.50',{exact:true}).waitFor();
  await panel.getByText('SYNTHB: Unavailable',{exact:true}).click();
  await panel.getByText('Source-only gross FIFO (USD): 3.500.',{exact:false}).waitFor();
  await panel.getByText('Legacy fields differ; not included in verified gross subtotal.',{exact:false}).waitFor();
  await group.getByLabel('Reason for revocation').fill('Review corrected source ledger');
  await group.getByRole('button',{name:'Revoke SYNTHB source claim'}).click();
  await page.getByRole('button',{name:'Cancel',exact:true}).click();assert.equal(revokes,0);
  await group.getByRole('button',{name:'Revoke SYNTHB source claim'}).click();
  await page.getByRole('button',{name:'Revoke exact group evidence',exact:true}).click();
  await group.getByText('Source claim revoked; original evidence retained.',{exact:true}).waitFor();assert.equal(revokes,1);
  await page.getByRole('button',{name:'Switch role'}).click();assert.equal(await page.getByText('Commit equivalent execution-group evidence',{exact:true}).count(),0);
  console.log('PASS actual 375px controlled group preview/cancel/apply/read/revoke; restricted hidden');
 }finally{await browser?.close();await server.close();}
}else{await commitBatch([a,b]);}
assert.equal((await write(a)).already_recorded,true);
const scoped=await read();
assert.equal(scoped.symbols.find(x=>x.symbol==='SYNTHA').state,'verified_gross_basis');
assert.equal(buildExactVerifiedRealizedProjection(scoped).verifiedCount,1);
await assert.rejects(write({...a,statement_evidence_hash:'2'.repeat(64)}),/Conflicting or stale replay/);
await assert.rejects(db.exec("update exact_equivalent_group_commits set symbol='x'"),/permission denied|Immutable/);
await db.exec('reset role');
assert.equal(await snap(),original);
await db.exec("set app.uid='"+v+"';set role authenticated");
await assert.rejects(write(a),/Admin required/);
assert.equal(Number((await db.query('select count(*) n from exact_equivalent_group_sources')).rows[0].n),0);
await db.exec("reset role;set app.uid='"+u+"'");
await db.query("update investment_transactions set total=15 where id=$1",[a.groups[0].legacy_ids[0]]);
await db.exec('set role authenticated');
assert.equal((await read()).symbols.find(x=>x.symbol==='SYNTHA').state,'incomplete');
await assert.rejects(write(a),/Conflicting or stale replay/);
const revoke=async(id,reason)=>(await db.query('select public.revoke_exact_equivalent_group_evidence($1,$2) r',[id,reason])).rows[0].r;
assert.equal(await revoke(b.id,'Review corrected source ledger'),true);
assert.equal(await revoke(b.id,'Review corrected source ledger'),true);
await assert.rejects(revoke(b.id,'A conflicting reason'),/Conflicting immutable revocation/);
assert.equal((await read()).symbols.find(x=>x.symbol==='SYNTHB').equivalentGroupSource,undefined);
await assert.rejects(write(b),/Source group revoked/);
assert.equal(Number((await db.query('select count(*) n from exact_equivalent_group_sources')).rows[0].n),6);
await db.close();
console.log('PASS group proof');
