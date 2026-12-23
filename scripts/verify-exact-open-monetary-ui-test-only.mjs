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
await db.exec("alter table public.corporate_action_events add column execution_date date,add column ratio_numerator numeric,add column ratio_denominator numeric; alter table public.investment_cost_lots add column source_corporate_action_id uuid;");
await db.exec('create table public.broker_statement_snapshots(id uuid primary key,user_id uuid,account_id uuid,portfolio_id uuid,as_of_date date,capital numeric,cash numeric,market_value numeric)');
await db.query("insert into public.broker_statement_snapshots values(gen_random_uuid(),$1,$2,$3,'2025-01-05',999.99,196.17,815.551)",[u,invest,pf]);
await db.exec(readFileSync('./supabase/migrations/20261223152000_exact_closed_monetary_correction.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261223161000_exact_equivalent_group_source_evidence.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261223161100_exact_native_sar_source_evidence.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261223161201_exact_group_native_settlement_reader.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261223161204_verified_native_nontrade_evidence.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261223161231_exact_group_singleton_date_correction.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261223161232_exact_open_group_singleton_monetary_preview.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261223161234_exact_open_group_singleton_monetary_write.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261223161236_exact_split_source_evidence.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261223161237_exact_corporate_cash_source_evidence.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261223161802_exact_singleton_in_app_prepare.sql','utf8'));
const id=n=>'10000000-0000-0000-0000-'+String(n).padStart(12,'0');
const events=[{id:id(11),trade_date:'2025-03-10',trade_time:'09:00:00',rank:0,type:'buy',quantity:'2',price:'4',cash_sar:'30',source_hash:'a'.repeat(64)},{id:id(12),trade_date:'2025-03-10',trade_time:'09:00:01',rank:1,type:'buy',quantity:'2',price:'4',cash_sar:'30',source_hash:'b'.repeat(64)},{id:id(13),trade_date:'2025-03-11',trade_time:'09:00:00',rank:0,type:'buy',quantity:'1',price:'5.1234',cash_sar:'19.2',source_hash:'c'.repeat(64)}];
await db.query("insert into holdings values($1,$2,$3,'SYNTH',5,4.224,5,25,0,null)",[id(2),u,pf]);
for(let i=0;i<3;i++){
 const e=events[i],dt=e.trade_date;
 await db.query("insert into investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency) values($1,$2,$3,$4,$5,'buy','SYNTH',$6,$7,$8,'USD')",[id(21+i),u,invest,pf,dt,e.quantity,e.price,i===2?'5.12':'8']);
 await db.query("insert into investment_cost_lots(id,user_id,portfolio_id,symbol,market,acquisition_date,quantity_remaining,cost_per_share,book_currency,source_transaction_id) values($1,$2,$3,'SYNTH','US',$4,$5,$6,'USD',$7)",[id(41+i),u,pf,dt,e.quantity,i===2?'5.12':e.price,id(21+i)]);
}
const expected_versions=(await db.query("select jsonb_object_agg(id::text,updated_at) versions from investment_transactions where symbol='SYNTH'")).rows[0].versions;
const gp={id:id(31),account_id:invest,portfolio_id:pf,symbol:'SYNTH',anchor_id:iAnchor,expected_cash:'196.17',expected_versions,statement_evidence_hash:'1'.repeat(64),reference_fx:'3.75',events,groups:[{id:id(32),source_ids:[id(11),id(12)],legacy_ids:[id(21),id(22)]},{id:id(33),source_ids:[id(13)],legacy_ids:[id(23)]}]};
const expected_lot=(await db.query("select to_jsonb(l) x from investment_cost_lots l where id=$1",[id(43)])).rows[0].x;
const expected_holding=(await db.query("select to_jsonb(h) r from holdings h where symbol='SYNTH'")).rows[0].r;
const p={expected_holding,id:id(51),commit_id:gp.id,group_id:id(33),anchor_id:iAnchor,expected_cash:'196.17',expected_lot};
await db.exec("set app.uid='"+u+"';set role authenticated");
assert.equal((await db.query("select public.commit_exact_equivalent_group_batch($1::jsonb) r",[JSON.stringify([gp])])).rows[0].r.results[0].ledger_field_difference_count,1);
const read=async()=>(await db.query('select public.read_exact_execution_evidence_scope($1) r',[pf])).rows[0].r;

const state=async()=>JSON.stringify((await db.query("select (select jsonb_agg(to_jsonb(x) order by id) from accounts x where user_id=auth.uid()) a,(select jsonb_agg(to_jsonb(x) order by id) from investment_transactions x where user_id=auth.uid()) t,(select jsonb_agg(to_jsonb(x) order by id) from holdings x where user_id=auth.uid()) h,(select jsonb_agg(to_jsonb(x) order by id) from investment_cost_lots x where user_id=auth.uid()) l")).rows[0]);
const pre=await state(),params=['money_apply',id(99),iAnchor,gp.id,id(33),null,null];
const prepare=async(args=params)=>(await db.query('select public.prepare_exact_singleton_in_app($1,$2,$3,$4,$5,$6,$7) r',args)).rows[0].r;
const inert=await prepare();assert.equal(inert.financialMutation,false);assert.equal(inert.reviewedCash,'196.17');assert.equal(inert.requestId,id(99));assert.equal(await state(),pre);
await assert.rejects(prepare([params[0],id(99),bAnchor,gp.id,id(33),null,null]),/cash anchor/);assert.equal(await state(),pre);
await assert.rejects(prepare([params[0],id(99),iAnchor,gp.id,id(32),null,null]),/source singleton/);assert.equal(await state(),pre);
await db.exec('reset role');await db.query("update users set role='Admin' where id=$1",[v]);await db.exec("set app.uid='"+v+"';set role authenticated");await assert.rejects(prepare(),/Active owned source claim/);
await db.exec('reset role');await db.query("update users set role='Restricted' where id=$1",[v]);await db.exec("set app.uid='"+v+"';set role authenticated");await assert.rejects(prepare(),/Approved Admin/);
await db.exec('reset role');await db.exec("set app.uid='';set role anon");await assert.rejects(prepare(),/permission denied/);await db.exec('reset role');await db.exec("set app.uid='"+u+"';set role authenticated");assert.equal(await state(),pre);

// A stale prepared CAS must never accept a changed lot. Synthetic transaction rolled back.
await db.exec('begin;reset role;');
await db.query("update investment_cost_lots set cost_per_share=cost_per_share+0.0001 where id=$1",[id(43)]);
await db.exec("set role authenticated;set app.uid='"+u+"'");
await assert.rejects(db.query('select public.commit_exact_open_group_singleton_monetary($1) r',[inert.planText]),/CAS|basis differs|Lot date/i);
await db.exec('rollback');assert.equal(await state(),pre);
// Revoked source claim cannot be prepared even with the exact original IDs.
await db.exec('begin');await db.query('select public.revoke_exact_equivalent_group_evidence($1,$2)',[gp.id,'Synthetic revocation check']);
await assert.rejects(prepare(),/Active owned source claim/);await db.exec('rollback');assert.equal(await state(),pre);
console.log('PASS stale exact CAS and revoked source claim fail closed; rollback leaves synthetic fingerprint unchanged.');
console.log('PASS ID-only authenticated prepare read-only; exact owner/cash/unique group, foreign Admin/Restricted/anon denied, no financial mutation.');
if(process.argv.includes('--db-only')){await db.close();process.exit(0);}
const {chromium}=await import('@playwright/test'),{createServer}=await import('vite'),{default:react}=await import('@vitejs/plugin-react');
process.env.VITE_SUPABASE_URL='http://127.0.0.1:54321';process.env.VITE_SUPABASE_ANON_KEY='synthetic-key-no-production';
const server=await createServer({configFile:false,plugins:[react()],server:{host:'127.0.0.1',port:5205,strictPort:true}});let browser;let commits=0,revokes=0,preparedId=null;
try{
 await server.listen();browser=await chromium.launch({executablePath:process.env.FINOVA_TEST_CHROMIUM,headless:true,args:['--no-sandbox']});
 const page=await browser.newPage({viewport:{width:375,height:812}});
 await page.route('http://127.0.0.1:54321/**',async route=>{
  const headers={'access-control-allow-origin':'*','access-control-allow-headers':'*','access-control-allow-methods':'POST,OPTIONS','content-type':'application/json'};
  if(route.request().method()==='OPTIONS')return route.fulfill({status:204,headers});
  const payload=route.request().postDataJSON(),url=route.request().url();try{
   let data;
   if(url.endsWith('/rpc/prepare_exact_singleton_in_app')){
    if(payload.p_kind.endsWith('_apply'))preparedId=payload.p_request;
    data=(await db.query('select public.prepare_exact_singleton_in_app($1,$2,$3,$4,$5,$6,$7) r',[payload.p_kind,payload.p_request,payload.p_anchor,payload.p_commit,payload.p_group,payload.p_correction,payload.p_reason])).rows[0].r;
   }
   else if(url.endsWith('/rpc/preview_exact_open_group_singleton_monetary'))data=(await db.query('select public.preview_exact_open_group_singleton_monetary($1) r',[payload.p_text])).rows[0].r;
   else if(url.endsWith('/rpc/commit_exact_open_group_singleton_monetary')){commits++;data=(await db.query('select public.commit_exact_open_group_singleton_monetary($1) r',[payload.p_text])).rows[0].r;}
   else if(url.endsWith('/rpc/preview_exact_group_singleton_date_reversal'))data=(await db.query('select public.preview_exact_group_singleton_date_reversal($1::jsonb) r',[JSON.stringify(payload.p)])).rows[0].r;
   else if(url.endsWith('/rpc/reverse_exact_group_singleton_date_correction')){revokes++;data=(await db.query('select public.reverse_exact_group_singleton_date_correction($1::jsonb) r',[JSON.stringify(payload.p)])).rows[0].r;}
   else if(url.endsWith('/rpc/preview_reverse_exact_open_group_singleton_monetary'))data=(await db.query('select public.preview_reverse_exact_open_group_singleton_monetary($1) r',[payload.p_text])).rows[0].r;
   else if(url.endsWith('/rpc/reverse_exact_open_group_singleton_monetary')){revokes++;data=(await db.query('select public.reverse_exact_open_group_singleton_monetary($1) r',[payload.p_text])).rows[0].r;}
   else if(url.endsWith('/rpc/read_exact_execution_evidence_scope'))data=await read();
   else throw Error('unknown fixture route');
   await route.fulfill({status:200,headers,body:JSON.stringify(data)});
  }catch(e){await route.fulfill({status:400,headers,body:JSON.stringify({message:e.message})})}
 });

 await page.goto('http://127.0.0.1:5205/e2e/fixtures/exact-open-monetary-test-only.html');
 const panel=page.locator('[aria-label="Exact monetary singleton test"]'),reader=page.locator('[aria-label="Independently verified gross realized audit"]');
 assert.equal(await panel.locator('input[type=file]').count(),0);await panel.getByLabel('Source commit ID').fill(p.commit_id);await panel.getByLabel('Source group ID').fill(p.group_id);await panel.getByLabel('Current cash anchor ID').fill(p.anchor_id);await panel.getByRole('checkbox').check();
 await panel.getByRole('button',{name:'Preview exact monetary change'}).click();await panel.getByText('Reviewed exact monetary correction. No financial rows changed.',{exact:true}).waitFor();assert.equal(commits,0);
 await panel.getByLabel('Source group ID').fill(id(32));assert.equal(await panel.getByRole('button',{name:'Confirm exact monetary change'}).count(),0);assert.equal(commits,0);
 await panel.getByLabel('Source group ID').fill(p.group_id);await panel.getByRole('checkbox').check();await panel.getByRole('button',{name:'Preview exact monetary change'}).click();await panel.getByText('Reviewed exact monetary correction. No financial rows changed.',{exact:true}).waitFor();assert.equal(commits,0);
 await panel.getByRole('button',{name:'Confirm exact monetary change'}).click();await page.getByRole('button',{name:'Cancel',exact:true}).click();assert.equal(commits,0);
 await page.setViewportSize({width:390,height:844});await panel.getByRole('button',{name:'Confirm exact monetary change'}).click();await page.getByRole('button',{name:'Apply exact monetary correction',exact:true}).click();
 await panel.getByText('Exact monetary correction applied. Cash and capital unchanged.',{exact:true}).waitFor();assert.equal(commits,1);await panel.getByText('Correction reference: '+preparedId,{exact:true}).waitFor();
 await page.getByText('Repair independently verified trade history',{exact:true}).click();await reader.locator('select').selectOption(pf);await reader.getByRole('button',{name:'Read exact verified history'}).click();await reader.getByText('Verified gross scope: 1 of 1 symbols.',{exact:false}).waitFor();
 await panel.getByRole('combobox').selectOption('reverse');
 const rev={id:id(52),correction_id:preparedId,anchor_id:iAnchor,expected_cash:'196.17',reason:'Restore previously reviewed original gross'};
 await panel.getByLabel('Correction ID').fill(preparedId);await panel.getByLabel('Current cash anchor ID').fill(rev.anchor_id);await panel.getByLabel('Reversal reason').fill(rev.reason);await panel.getByRole('checkbox').check();
 await panel.getByRole('button',{name:'Preview exact monetary change'}).click();await panel.getByText('Reviewed exact monetary correction. No financial rows changed.',{exact:true}).waitFor();assert.equal(revokes,0);
 await panel.getByRole('button',{name:'Confirm exact monetary change'}).click();await page.getByRole('button',{name:'Cancel',exact:true}).click();assert.equal(revokes,0);
 await panel.getByRole('button',{name:'Confirm exact monetary change'}).click();await page.getByRole('button',{name:'Reverse exact monetary correction',exact:true}).click();await panel.getByText('Exact monetary reversal complete. Cash and capital unchanged.',{exact:true}).waitFor();assert.equal(revokes,1);
 await reader.getByRole('button',{name:'Read exact verified history'}).click();await reader.getByText('Verified gross scope: 0 of 1 symbols.',{exact:false}).waitFor();
 await page.getByRole('button',{name:'Switch role'}).click();assert.equal(await panel.count(),0);
 console.log('PASS actual 375/390px open monetary preview/cancel/apply/canonical read/restricted hidden.');
}finally{await browser?.close();await server.close();await db.close();}
