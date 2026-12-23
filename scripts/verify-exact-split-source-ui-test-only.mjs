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
await db.exec("alter table public.corporate_action_events add column execution_date date,add column ratio_numerator numeric,add column ratio_denominator numeric;");
for(const table of ["holdings","corporate_action_events","investment_cost_lots"]) await db.exec("ALTER TABLE public."+table+" ENABLE ROW LEVEL SECURITY; CREATE POLICY owned_exact_read ON public."+table+" FOR SELECT TO authenticated USING(user_id=auth.uid()); GRANT SELECT ON public."+table+" TO authenticated;");
await db.exec('alter table public.investment_cost_lots add column source_corporate_action_id uuid');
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
const id=n=>'10000000-0000-0000-0000-'+String(n).padStart(12,'0');
const event=(n,date,phase,type,quantity,price,cash)=>({id:id(n),trade_date:date,trade_time:'09:00:00',rank:0,unit_phase:phase,type,quantity,price,cash_sar:cash,source_hash:n.toString(16).padStart(64,'0')});
const action={numerator:'1',denominator:'5',effective_date:'2025-03-11',adjusted_trading_date:'2025-03-12',official_source_hash:'f'.repeat(64),official_source_hash_kind:'canonical_verified_fact_sha256',official_source_url:'https://example.invalid/split',unit_phase_basis:'official_first_split_adjusted_trading_date',cash_in_lieu:'none_proven',post_split_quantity:'4'};
const events=[event(1,'2025-03-10','pre','buy','20','2.125','159.375'),event(2,'2025-03-12','post','sell','2','12','90')];
const preview=async(e=events,a=action)=>(await db.query('select public.preview_exact_split_source_evidence($1::jsonb,$2::jsonb) r',[JSON.stringify(e),JSON.stringify(a)])).rows[0].r;
const r=await preview();assert.equal(r.normalized_summary.fifo_realized_exact_usd,'2.750');assert.equal(r.normalized_summary.quantity,'2');assert.equal(r.post_split_quantity,'4');assert.equal(r.normalized_summary.wac_average.numerator,'85');assert.equal(r.normalized_summary.wac_average.denominator,'8');
const forward=await preview([event(3,'2025-03-10','pre','buy','3','10','112.5'),event(4,'2025-03-12','post','sell','2','6','45')],{...action,numerator:'2',denominator:'1',post_split_quantity:'6'});
assert.equal(forward.normalized_summary.quantity,'4');assert.equal(forward.normalized_summary.fifo_realized_exact_usd,'2');
await assert.rejects(preview(events,{...action,post_split_quantity:'3'}),/entitlement not confirmed/);
await assert.rejects(preview(events,{...action,cash_in_lieu:'unknown'}),/no-CIL proof/);
await assert.rejects(preview([{...events[0],unit_phase:'post'},events[1]]),/units conflict/);
await assert.rejects(preview(events,{...action,numerator:'3',denominator:'1',post_split_quantity:'60'}),/Non-terminating/);
const synth=async(sym,offset,ev,act,applied)=>{
 await db.query("insert into holdings values($1,$2,$3,$4,$5,0,0,0,999,null)",[id(offset),u,pf,sym,sym==='REVERSE'?'2':'4']);
 const links=[];
 for(let i=0;i<ev.length;i++){
  const e=ev[i],lid=id(offset+10+i);await db.query("insert into investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency) values($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,'USD')",[lid,u,invest,pf,e.trade_date,e.type,sym,e.quantity,e.price,String(Number(e.quantity)*Number(e.price))]);links.push({source_id:e.id,legacy_id:lid});
 }
 if(applied)await db.query("insert into corporate_action_events(id,user_id,portfolio_id,symbol,status,action_type,execution_date,ratio_numerator,ratio_denominator) values($1,$2,$3,$4,'applied','reverse_stock_split',$5,$6,$7)",[id(offset+30),u,pf,sym,act.adjusted_trading_date,String(BigInt(act.numerator)*23n),String(BigInt(act.denominator)*23n)]);
 const versions=(await db.query("select jsonb_object_agg(id::text,updated_at) versions from investment_transactions where symbol=$1",[sym])).rows[0].versions;
 return {id:id(offset+40),account_id:invest,portfolio_id:pf,anchor_id:iAnchor,expected_cash:'196.17',symbol:sym,expected_versions:versions,action:act,applied_event_id:applied?id(offset+30):null,statement_hash:'1'.repeat(64),events:ev,legacy_links:links};
};
const rev=await synth('REVERSE',100,events,action,true);
const fwd=await synth('FORWARD',200,[event(3,'2025-03-10','pre','buy','3','10','112.5'),event(4,'2025-03-12','post','sell','2','6','45')],{...action,numerator:'2',denominator:'1',post_split_quantity:'6'},false);
const snap=async()=>JSON.stringify((await db.query("select (select jsonb_agg(to_jsonb(x) order by id) from accounts x) accounts,(select jsonb_agg(to_jsonb(x) order by id) from investment_transactions x) ledger,(select jsonb_agg(to_jsonb(x) order by id) from holdings x) holdings,(select jsonb_agg(to_jsonb(x) order by id) from investment_cost_lots x) lots,(select jsonb_agg(to_jsonb(x) order by id) from corporate_action_events x) actions")).rows[0]);
const original=await snap();const write=async(p)=>(await db.query('select public.commit_exact_split_source_evidence($1::jsonb) r',[JSON.stringify(p)])).rows[0].r;
const read=async()=>(await db.query('select public.read_exact_execution_evidence_scope($1) r',[pf])).rows[0].r;
await db.exec("set app.uid='"+u+"';set role authenticated");
await assert.rejects(write({...rev,applied_event_id:null}),/must be explicitly identified/);

const {chromium}=await import('@playwright/test'),{createServer}=await import('vite'),{default:react}=await import('@vitejs/plugin-react');
process.env.VITE_SUPABASE_URL='http://127.0.0.1:54321';process.env.VITE_SUPABASE_ANON_KEY='synthetic-key-no-production';
const server=await createServer({configFile:false,plugins:[react()],server:{host:'127.0.0.1',port:5206,strictPort:true}});let browser;let commits=0,revokes=0;
try{
 await server.listen();browser=await chromium.launch({executablePath:process.env.FINOVA_TEST_CHROMIUM,headless:true,args:['--no-sandbox']});
 const page=await browser.newPage({viewport:{width:375,height:812}});
 await page.route('http://127.0.0.1:54321/**',async route=>{
  const headers={'access-control-allow-origin':'*','access-control-allow-headers':'*','access-control-allow-methods':'POST,OPTIONS','content-type':'application/json'};
  if(route.request().method()==='OPTIONS')return route.fulfill({status:204,headers});
  const payload=route.request().postDataJSON(),url=route.request().url();try{
   let data;
   if(url.endsWith('/rpc/list_exact_split_source_evidence'))data=(await db.query('select public.list_exact_split_source_evidence() r')).rows[0].r;
   else if(url.endsWith('/rpc/preview_exact_split_source_commit'))data=(await db.query('select public.preview_exact_split_source_commit($1::jsonb) r',[JSON.stringify(payload.p)])).rows[0].r;
   else if(url.endsWith('/rpc/commit_exact_split_source_evidence')){commits++;data=await write(payload.p);}
   else if(url.endsWith('/rpc/revoke_exact_split_source_evidence')){revokes++;data=(await db.query('select public.revoke_exact_split_source_evidence($1,$2) r',[payload.p_commit,payload.p_reason])).rows[0].r;}
   else throw Error('unknown fixture route');
   await route.fulfill({status:200,headers,body:JSON.stringify(data)});
  }catch(e){await route.fulfill({status:400,headers,body:JSON.stringify({message:e.message})})}
 });
 await page.goto('http://127.0.0.1:5206/e2e/fixtures/exact-split-source-test-only.html');
 await page.getByText('Commit official split source provenance',{exact:true}).click();
 await page.locator('input[type=file]').setInputFiles({name:'reviewed-reverse.json',mimeType:'application/json',buffer:Buffer.from(JSON.stringify(rev))});
 await page.getByRole('checkbox').check();await page.getByRole('button',{name:'Preview split source evidence'}).click();await page.getByText('Reviewed official split provenance. No corporate action or financial rows changed.',{exact:true}).waitFor();await page.getByText('Existing applied event matched; no reapply',{exact:false}).waitFor();
 assert.equal(commits,0);await page.getByRole('button',{name:'Commit reviewed split provenance'}).click();await page.getByRole('button',{name:'Cancel',exact:true}).click();assert.equal(commits,0);
 await page.getByRole('button',{name:'Commit reviewed split provenance'}).click();await page.getByRole('button',{name:'Record split source proof',exact:true}).click();await page.getByText('Split source proof recorded only. Financial and action fingerprint unchanged.',{exact:true}).waitFor();assert.equal(commits,1);await page.getByText('Dated source proof recorded (ledger not corrected)',{exact:false}).waitFor();await page.getByText('Net realized unavailable; not included in exact ledger gross totals.',{exact:false}).waitFor();
 await page.setViewportSize({width:390,height:844});
 await page.locator('input[type=file]').setInputFiles({name:'reviewed-forward.json',mimeType:'application/json',buffer:Buffer.from(JSON.stringify(fwd))});
 await page.getByRole('checkbox').check();await page.getByRole('button',{name:'Preview split source evidence'}).click();await page.getByText('No existing applied event; provenance only',{exact:false}).waitFor();
 await page.getByRole('button',{name:'Commit reviewed split provenance'}).click();await page.getByRole('button',{name:'Record split source proof',exact:true}).click();await page.getByText('Split source proof recorded only. Financial and action fingerprint unchanged.',{exact:true}).waitFor();assert.equal(commits,2);
 const sc=await read();assert.equal(sc.symbols.find(x=>x.symbol==='REVERSE').splitSource.existingAppliedEvent,true);assert.equal(sc.symbols.find(x=>x.symbol==='FORWARD').splitSource.existingAppliedEvent,false);assert.equal(buildExactVerifiedRealizedProjection(sc).verifiedCount,0);
 await page.getByLabel('Reason for split proof revocation').fill('Review source provenance');
 await page.getByRole('button',{name:'Revoke FORWARD source proof'}).click();await page.getByRole('button',{name:'Cancel',exact:true}).click();assert.equal(revokes,0);
 await page.getByRole('button',{name:'Revoke FORWARD source proof'}).click();await page.getByRole('button',{name:'Revoke split source proof',exact:true}).click();await page.getByText('Split source claim revoked; original evidence retained.',{exact:true}).waitFor();assert.equal(revokes,1);
 assert.equal((await read()).symbols.find(x=>x.symbol==='FORWARD').splitSource,undefined);
 await page.getByRole('button',{name:'Switch role'}).click();assert.equal(await page.getByText('Commit official split source provenance',{exact:true}).count(),0);
 await db.exec('reset role');assert.equal(await snap(),original);
 console.log('PASS actual 375/390px split source preview/cancel/commit with existing and absent events, no reapply, source-only read, revoke/cancel, unchanged financial/action fingerprint, restricted hidden.');
}finally{await browser?.close();await server.close();await db.close();}
