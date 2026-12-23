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
await db.exec(readFileSync('./supabase/migrations/20261223161237_exact_corporate_cash_source_evidence.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261223161802_exact_singleton_in_app_prepare.sql','utf8'));
await db.exec("alter table public.holdings add column updated_at timestamptz default now();create trigger trg_holdings_updated_at before update on public.holdings for each row execute function public.set_updated_at();create trigger trg_investment_transactions_updated_at before update on public.investment_transactions for each row execute function public.set_updated_at();alter table public.investment_cost_lots alter column quantity_remaining type numeric(18,6),alter column cost_per_share type numeric(18,4);");
await db.exec(readFileSync('./supabase/migrations/20261223170605_verified_native_dividend_basis_resolution.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261223171451_exact_split_ledger_correction.sql','utf8'));
const id=n=>'10000000-0000-0000-0000-'+String(n).padStart(12,'0');
const event=(n,date,phase,type,quantity,price,cash)=>({id:id(n),trade_date:date,trade_time:'09:00:00',rank:0,unit_phase:phase,type,quantity,price,cash_sar:cash,source_hash:n.toString(16).padStart(64,'0')});
const action={numerator:'1',denominator:'5',effective_date:'2025-03-11',adjusted_trading_date:'2025-03-12',official_source_hash:'f'.repeat(64),official_source_hash_kind:'canonical_verified_fact_sha256',official_source_url:'https://example.invalid/split',unit_phase_basis:'official_first_split_adjusted_trading_date',cash_in_lieu:'none_proven',post_split_quantity:'3'};
const events=[event(11,'2025-03-09','pre','buy','5','1.1','20.625'),event(12,'2025-03-10','pre','buy','10','1.2','45'),event(13,'2025-03-12','post','sell','1','8','30')];
const synth=async(sym,offset,ev,act,applied,holding,avg)=>{
 await db.query('insert into holdings(id,user_id,portfolio_id,symbol,quantity,avg_cost,current_price,current_value,realized_pnl,unrealized_pnl) values($1,$2,$3,$4,$5,$6,9,18,0,null)',[id(offset),u,pf,sym,holding,avg]);
 const links=[];
 for(let i=0;i<ev.length;i++){
 const e=ev[i],lid=id(offset+10+i),px=i===1&&sym==='REVSYNTH'?'1.21':e.price,tot=String(Number(e.quantity)*Number(px));
 await db.query("insert into investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency,linked_cash_account_id) values($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,'USD',$11)",[lid,u,invest,pf,e.trade_date,e.type,sym,e.quantity,px,tot,bank]);
 links.push({source_id:e.id,legacy_id:lid});
 if(e.type==='buy')await db.query("insert into investment_cost_lots(id,user_id,portfolio_id,symbol,market,acquisition_date,quantity_remaining,cost_per_share,book_currency,source_transaction_id) values($1,$2,$3,$4,'US',$5,$6,$7,'USD',$8)",[id(offset+20+i),u,pf,sym,e.trade_date,e.quantity,px,lid]);
 }
 if(applied)await db.query("insert into corporate_action_events(id,user_id,portfolio_id,symbol,status,action_type,execution_date,ratio_numerator,ratio_denominator) values($1,$2,$3,$4,'applied','reverse_stock_split',$5,23,115)",[id(offset+30),u,pf,sym,act.adjusted_trading_date]);
 const versions=(await db.query("select jsonb_object_agg(id::text,updated_at) versions from investment_transactions where symbol=$1",[sym])).rows[0].versions;
 return {id:id(offset+40),account_id:invest,portfolio_id:pf,anchor_id:iAnchor,expected_cash:'196.17',symbol:sym,expected_versions:versions,action:act,applied_event_id:applied?id(offset+30):null,statement_hash:'1'.repeat(64),events:ev,legacy_links:links};
};
const rev=await synth('REVSYNTH',100,events,action,true,'2','5.8333');
const fwd=await synth('FWDSYNTH',200,[event(21,'2025-03-09','pre','buy','3','10','112.5'),event(22,'2025-03-12','post','sell','2','6','45')],{...action,numerator:'2',denominator:'1',post_split_quantity:'6'},false,'4','4.9999');
const before=async(sym)=>(await db.query("select jsonb_build_object('hold',(select to_jsonb(h) from holdings h where symbol=$1),'rows',(select jsonb_agg(to_jsonb(t) order by id) from investment_transactions t where symbol=$1),'lots',(select jsonb_agg(to_jsonb(l) order by id) from investment_cost_lots l where symbol=$1),'accounts',(select jsonb_agg(to_jsonb(a) order by id) from accounts a),'actions',(select jsonb_agg(to_jsonb(c) order by id) from corporate_action_events c)) r",[sym])).rows[0].r;
const origRev=await before('REVSYNTH'),origFwd=await before('FWDSYNTH');
await db.exec("set app.uid='"+u+"';set role authenticated");
const source=async(p)=>(await db.query('select public.commit_exact_split_source_evidence($1::jsonb) r',[JSON.stringify(p)])).rows[0].r;
assert.equal((await source(rev)).corporate_action_reapplied,false);assert.equal((await source(fwd)).corporate_action_reapplied,false);
const preview=async(p,request)=>(await db.query('select public.preview_exact_split_ledger_correction($1,$2,$3) r',[p.id,iAnchor,request])).rows[0].r;
const apply=async(p,request,h)=>(await db.query('select public.commit_exact_split_ledger_correction($1,$2,$3,$4) r',[p.id,iAnchor,request,h])).rows[0].r;
const canonical=async()=>buildExactVerifiedRealizedProjection((await db.query('select public.read_exact_execution_evidence_scope($1) r',[pf])).rows[0].r);
const read=async()=>(await db.query('select public.read_exact_split_ledger_basis($1) r',[pf])).rows[0].r;

const {chromium}=await import('@playwright/test'),{createServer}=await import('vite'),{default:react}=await import('@vitejs/plugin-react');
process.env.VITE_SUPABASE_URL='http://127.0.0.1:54321';process.env.VITE_SUPABASE_ANON_KEY='synthetic-key-no-production';
const server=await createServer({configFile:false,plugins:[react()],server:{host:'127.0.0.1',port:5251,strictPort:true}});let browser;let writes=0,reversals=0;
try{
 await server.listen();browser=await chromium.launch({executablePath:process.env.FINOVA_TEST_CHROMIUM,headless:true,args:['--no-sandbox','--disable-dev-shm-usage']});const page=await browser.newPage({viewport:{width:375,height:812}});
 await page.route('http://127.0.0.1:54321/**',async route=>{const headers={'access-control-allow-origin':'*','access-control-allow-headers':'*','access-control-allow-methods':'POST,OPTIONS','content-type':'application/json'};if(route.request().method()==='OPTIONS')return route.fulfill({status:204,headers});const a=route.request().postDataJSON(),url=route.request().url();try{let d;
 if(url.endsWith('/preview_exact_split_ledger_correction'))d=(await db.query('select public.preview_exact_split_ledger_correction($1,$2,$3) r',[a.p_source,a.p_anchor,a.p_request])).rows[0].r;
 else if(url.endsWith('/commit_exact_split_ledger_correction')){writes++;d=(await db.query('select public.commit_exact_split_ledger_correction($1,$2,$3,$4) r',[a.p_source,a.p_anchor,a.p_request,a.p_review_hash])).rows[0].r;}
 else if(url.endsWith('/preview_exact_split_ledger_reversal'))d=(await db.query('select public.preview_exact_split_ledger_reversal($1,$2,$3,$4) r',[a.p_correction,a.p_anchor,a.p_request,a.p_reason])).rows[0].r;
 else if(url.endsWith('/reverse_exact_split_ledger_correction')){reversals++;d=(await db.query('select public.reverse_exact_split_ledger_correction($1,$2,$3,$4,$5) r',[a.p_correction,a.p_anchor,a.p_request,a.p_reason,a.p_review_hash])).rows[0].r;}
 else throw Error('Unknown synthetic RPC');await route.fulfill({status:200,headers,body:JSON.stringify(d)});
 }catch(e){await route.fulfill({status:400,headers,body:JSON.stringify({message:e.message})});}});
 await page.goto('http://127.0.0.1:5251/e2e/fixtures/exact-split-ledger-correction.html');const panel=page.locator('[aria-label="Exact split ledger correction"]');
 assert.equal(await panel.locator('input[type=file]').count(),0);
 await panel.getByLabel('Split source evidence ID').fill(rev.id);await panel.getByLabel('Current cash anchor ID').fill(iAnchor);await panel.getByRole('checkbox').check();
 await panel.getByRole('button',{name:'Preview exact split correction'}).click();await panel.getByText('Exact historical review prepared. No financial rows changed.',{exact:true}).waitFor();await panel.getByText('35/6 USD/unit',{exact:false}).waitFor();
 assert.equal(writes,0);await panel.getByRole('button',{name:'Confirm reviewed split change'}).click();await page.getByRole('button',{name:'Cancel',exact:true}).click();assert.equal(writes,0);
 await panel.getByRole('button',{name:'Confirm reviewed split change'}).click();await page.getByRole('button',{name:'Apply reviewed split correction',exact:true}).click();await panel.getByText('Split ledger correction applied. Cash, capital and current quantity unchanged.',{exact:true}).waitFor();assert.equal(writes,1);
 const reference=await panel.getByText('Correction reference:',{exact:false}).textContent();const correction=reference.split(': ')[1];assert.ok(correction);
 await page.setViewportSize({width:390,height:844});await panel.getByLabel('Action').selectOption('reverse');await panel.getByLabel('Split correction ID').fill(correction);await panel.getByLabel('Reversal reason').fill('Reviewed historical reversal');await panel.getByRole('checkbox').check();await panel.getByRole('button',{name:'Preview exact split correction'}).click();await panel.getByText('Exact historical review prepared. No financial rows changed.',{exact:true}).waitFor();
 await panel.getByRole('button',{name:'Confirm reviewed split change'}).click();await page.getByRole('button',{name:'Cancel',exact:true}).click();assert.equal(reversals,0);await panel.getByRole('button',{name:'Confirm reviewed split change'}).click();await page.getByRole('button',{name:'Reverse reviewed split correction',exact:true}).click();await panel.getByText('Audited split ledger reversal complete. Source-only evidence retained.',{exact:true}).waitFor();assert.equal(reversals,1);
 await page.getByRole('button',{name:'Switch role'}).click();assert.equal(await panel.count(),0);
 await db.exec('reset role');const restored=await before('REVSYNTH');for(const k of ['rows','lots'])assert.deepEqual(restored[k].map(({updated_at,...x})=>x),origRev[k].map(({updated_at,...x})=>x));assert.deepEqual(restored.accounts,origRev.accounts);assert.deepEqual(restored.actions,origRev.actions);
 console.log('PASS actual React ID-only split correction UI 375/390 preview/cancel/apply, exact rational WAC, correction reference, reversal/cancel, restricted role hidden; no financial or action drift');
}finally{await browser?.close();await server.close();await db.close();}
