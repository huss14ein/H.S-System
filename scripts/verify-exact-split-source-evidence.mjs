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

const makeDup=async(symbol,base,native=false)=>{
 await db.query("insert into holdings values($1,$2,$3,$4,0,0,0,0,0,null)",[id(base),u,pf,symbol]);
 const b=id(base+1),s=id(base+2);await db.query("insert into investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency) values($1,$2,$3,$4,'2025-03-10','buy',$5,1,2,2,'USD'),($6,$2,$3,$4,'2025-03-11','sell',$5,1,2,2,'USD')",[b,u,invest,pf,symbol,s]);
 const rows=[{id:native?id(base+11):b,trade_date:'2025-03-10',trade_time:'09:00:00',rank:0,type:'buy',quantity:'1',price:'2',cash_sar:native?'2':'7.5',source_hash:events[0].source_hash},{id:native?id(base+12):s,trade_date:'2025-03-11',trade_time:'09:00:00',rank:0,type:'sell',quantity:'1',price:'2',cash_sar:native?'2':'7.5',source_hash:(base+2).toString(16).padStart(64,'0')}];
 const versions=(await db.query("select jsonb_object_agg(id::text,updated_at) v from investment_transactions where symbol=$1",[symbol])).rows[0].v;
 const plan={id:id(base+20),account_id:invest,portfolio_id:pf,symbol,anchor_id:iAnchor,expected_cash:'196.17',expected_versions:versions,events:rows};
 if(native)return {...plan,isin:'SA00SYNTH001',venue:'SAUDI_EXCHANGE',price_currency:'SAR',cash_currency:'SAR',statement_hash:'1'.repeat(64),identity_hash:'2'.repeat(64),legacy_links:[{source_id:rows[0].id,legacy_id:b},{source_id:rows[1].id,legacy_id:s}]};
 return {...plan,reference_fx:'3.75',statement_evidence_hash:'1'.repeat(64),prior_audit_id:null};
};
const dupOrd=await makeDup('DUPUSD',300),dupNat=await makeDup('9911',400,true);
const original=await snap();const write=async(p)=>(await db.query('select public.commit_exact_split_source_evidence($1::jsonb) r',[JSON.stringify(p)])).rows[0].r;
const read=async()=>(await db.query('select public.read_exact_execution_evidence_scope($1) r',[pf])).rows[0].r;
await db.exec("set app.uid='"+u+"';set role authenticated");
await assert.rejects(write({...rev,applied_event_id:null}),/must be explicitly identified/);
const previewCommit=async(p)=>(await db.query('select public.preview_exact_split_source_commit($1::jsonb) r',[JSON.stringify(p)])).rows[0].r;assert.equal((await previewCommit(rev)).financial_fingerprint_unchanged,true);assert.equal(Number((await db.query('select count(*) n from exact_split_source_evidence')).rows[0].n),0);assert.equal((await write(rev)).corporate_action_reapplied,false);
assert.equal((await write(rev)).already_recorded,true);
assert.equal((await write(fwd)).corporate_action_reapplied,false);
await assert.rejects(db.query('select public.commit_exact_execution_evidence_batch($1::jsonb)',[JSON.stringify([dupOrd])]),/Active split source hash already committed/);
await assert.rejects(db.query('select public.commit_exact_native_sar_source_evidence($1::jsonb)',[JSON.stringify(dupNat)]),/Active split source hash already committed/);
assert.equal(Number((await db.query('select count(*) n from exact_native_sar_source_evidence')).rows[0].n),0);

const sr=await read();assert.equal(sr.symbols.find(x=>x.symbol==='REVERSE').splitSource.existingAppliedEvent,true);
assert.equal(sr.symbols.find(x=>x.symbol==='FORWARD').splitSource.existingAppliedEvent,false);
assert.equal(buildExactVerifiedRealizedProjection(sr).verifiedCount,0);
const list=async()=>(await db.query('select public.list_exact_split_source_evidence() r')).rows[0].r;assert.equal((await list()).find(x=>x.symbol==='REVERSE').fresh,true);assert.equal((await list()).find(x=>x.symbol==='REVERSE').source_only,true);assert.equal((await list()).find(x=>x.symbol==='REVERSE').source_wac.numerator,'85');assert.equal((await list()).find(x=>x.symbol==='REVERSE').source_wac.denominator,'8');assert.equal((await list()).find(x=>x.symbol==='REVERSE').net_realized,'unavailable');
await db.exec('reset role');assert.equal(await snap(),original);
await db.exec("set app.uid='"+v+"';set role authenticated");await assert.rejects(write(rev),/Admin required/);assert.equal(Number((await db.query('select count(*) n from exact_split_source_evidence')).rows[0].n),0);
await db.exec("reset role;set app.uid='"+u+"'");
await db.query("update corporate_action_events set execution_date='2025-03-13' where id=$1",[rev.applied_event_id]);
await db.exec('set role authenticated');assert.equal((await read()).symbols.find(x=>x.symbol==='REVERSE').splitSource,undefined);assert.equal((await list()).find(x=>x.symbol==='REVERSE').fresh,false);
const revoke=async(id,reason)=>(await db.query('select public.revoke_exact_split_source_evidence($1,$2) r',[id,reason])).rows[0].r;
assert.equal(await revoke(fwd.id,'Review source provenance'),true);assert.equal(await revoke(fwd.id,'Review source provenance'),true);await assert.rejects(revoke(fwd.id,'Conflicting review'),/Conflicting immutable revocation/);
assert.equal((await read()).symbols.find(x=>x.symbol==='FORWARD').splitSource,undefined);assert.equal(Number((await db.query('select count(*) n from exact_split_source_evidence')).rows[0].n),2);
await db.close();console.log('PASS exact split source preview/append-only evidence; applied event preserved, no reapply or new event, no financial mutation, stale corporate event blocked');
