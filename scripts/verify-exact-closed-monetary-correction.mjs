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
const write=async(p=plans)=>(await db.query("select public.apply_exact_closed_monetary_batch($1,$2::jsonb) r",[batch,JSON.stringify(p)])).rows[0].r;
const reverse=async()=>(await db.query("select public.reverse_exact_closed_monetary_batch($1,$2,$3,$4) r",[reversal,batch,iAnchor,'196.17'])).rows[0].r;
await assert.rejects(write([plans[0],{...plans[1],expected_lots:[]}]),/Lot scope changed/);
assert.equal(await snap(),before,'atomic rollback all financial rows on failed second symbol');
assert.equal(Number((await db.query("select count(*) n from exact_closed_monetary_repairs")).rows[0].n),0);
const reviewed=(await db.query("select public.preview_exact_closed_monetary_batch($1,$2::jsonb) r",[batch,JSON.stringify(plans)])).rows[0].r;
assert.equal(reviewed.preview,true);assert.equal(reviewed.rows,2);assert.equal(reviewed.results[0].new_realized,'-0.005');
assert.equal(await snap(),before);assert.equal(Number((await db.query("select count(*) n from exact_closed_monetary_repairs")).rows[0].n),0);
await assert.rejects(db.query("select public.preview_exact_closed_monetary_batch($1,$2::jsonb) r",[batch,JSON.stringify([plans[0],{...plans[1],expected_lots:[]}])]),/Lot scope changed/);
assert.equal(await snap(),before);
await db.exec("reset role;create function fixture_unrelated_change() returns trigger language plpgsql as $$begin update public.accounts set balance=balance+1 where id='"+bank+"';update public.broker_statement_snapshots set market_value=market_value+1;return new;end;$$;create trigger fixture_unrelated_change after update on holdings for each row execute function fixture_unrelated_change();set role authenticated;");
await assert.rejects(write(),/Unrelated financial data changed/);assert.equal(await snap(),before);
await db.exec("reset role;drop trigger fixture_unrelated_change on holdings;drop function fixture_unrelated_change();set role authenticated;");
const res=await write();assert.equal(res.ok,true);assert.equal(res.rows,2);assert.equal(res.historical_cash_bridge,'unavailable');
assert.equal(res.results[0].gross_basis_delta_usd,'-0.005');assert.equal(res.results[0].reference_difference_sar,'0.000001');
const after=JSON.parse(await snap()),original=JSON.parse(before);
assert.deepEqual(after.accounts,original.accounts);assert.equal(after.trades.length,original.trades.length);assert.equal(after.lots.length,original.lots.length);
for(const t of after.trades){const old=original.trades.find(x=>x.id===t.id);assert.equal(t.linked_cash_account_id,old.linked_cash_account_id);assert.equal(t.quantity,old.quantity);}
assert.ok(after.holdings.every(h=>h.quantity===0&&h.realized_pnl===-0.005));assert.ok(after.lots.every(l=>l.quantity_remaining===0&&original.lots.some(x=>x.id===l.id&&x.source_transaction_id===l.source_transaction_id)));
const projection=buildExactVerifiedRealizedProjection((await db.query('select public.read_exact_execution_evidence_scope($1) r',[pf])).rows[0].r);
assert.equal(projection.verifiedCount,2);assert.deepEqual(projection.verifiedGrossSubtotalUsd,{numerator:'-1',denominator:'100'});assert.equal(projection.netRealized,'unavailable');
assert.equal((await write()).results.every(r=>r.already_applied),true);
await assert.rejects(write([plans[0]]),/Conflicting immutable batch retry/);
await db.exec("set app.uid='"+v+"';");await assert.rejects(db.query("select public.preview_exact_closed_monetary_batch($1,$2::jsonb) r",[batch,JSON.stringify(plans)]),/Approved Admin required/);await db.exec("set app.uid='"+u+"';");
assert.equal((await db.query("select has_function_privilege('authenticated','public.exact_closed_monetary_unchanged_facts(uuid,uuid,uuid,text[])','execute') e")).rows[0].e,false);
assert.equal((await db.query("select has_function_privilege('anon','public.apply_exact_closed_monetary_batch(uuid,jsonb)','execute') e")).rows[0].e,false);
await assert.rejects(db.query("select public.revoke_exact_execution_evidence_batch($1,$2::uuid[])",[id(101),plans.map(p=>p.id)]),/complete monetary correction reversal/);
await db.exec("reset role");await db.exec("create function fixture_fail_reverse() returns trigger language plpgsql as $$begin if new.symbol='FIXB' and new.realized_pnl=1.11 then raise exception 'forced reversal failure';end if;return new;end;$$;create trigger fixture_fail_reverse before update on holdings for each row execute function fixture_fail_reverse();set role authenticated;");
const afterSnap=await snap();
const revPreview=(await db.query("select public.preview_reverse_exact_closed_monetary_batch($1,$2,$3,$4) r",[reversal,batch,iAnchor,'196.17'])).rows[0].r;assert.equal(revPreview.preview,true);assert.deepEqual(revPreview.symbols,['FIXA','FIXB']);assert.equal(await snap(),afterSnap);
await assert.rejects(reverse(),/forced reversal failure/);assert.equal(await snap(),afterSnap);
assert.equal(Number((await db.query("select count(*) n from exact_closed_monetary_reversals")).rows[0].n),0);
await db.exec("reset role;drop trigger fixture_fail_reverse on holdings;drop function fixture_fail_reverse();set role authenticated;");
assert.equal((await reverse()).rows,2);assert.equal((await reverse()).already_reversed,true);assert.equal(await snap(),before);
assert.equal(Number((await db.query("select count(*) n from exact_closed_monetary_repairs")).rows[0].n),2);
assert.equal(Number((await db.query("select count(*) n from exact_closed_monetary_reversals")).rows[0].n),2);
assert.equal(buildExactVerifiedRealizedProjection((await db.query('select public.read_exact_execution_evidence_scope($1) r',[pf])).rows[0].r).verifiedCount,0);
console.log('PASS closed exact monetary correction and append-only reversal: exact sub-cent gross/realized, source SAR difference separate, no current cash/capital changes, lot IDs/lineage preserved, failed second symbol rollback, stale/retry/independent revoke protected. No historical cash bridge or net claim.');
// Independently generated 5-symbol, 70-execution fixture; no private statement rows.
await db.exec("reset role; create table fixture_dated_roi(value numeric,capital numeric,cash numeric); insert into fixture_dated_roi values(810.04,1000.125,196.17);");
const larger=[];let sequence=2000,runningExpectedMilli=0n;
for(let index=0;index<5;index++){
 const symbol='SYNTH'+index, h=id(sequence++), events=[], expected_changes=[], expected_lots=[];
 await db.query("insert into holdings values($1,$2,$3,$4,0,0,0,0,9.99,0)",[h,u,pf,symbol]);
 const changes=index<3?3:2;
 for(let rank=0;rank<14;rank++){
  const rid=id(sequence++),type=rank<7?'buy':'sell',quantity='1';
  const minor=rank<7?10000+rank*125:11000+rank*125;
  const price=(minor/1000).toFixed(3), oldPrice=rank<changes?(minor/1000+0.25).toFixed(3):price;
  const cashMinor=BigInt(minor)*3750n+(rank===9?1n:0n);
  const cash=(cashMinor/1000000n).toString()+'.'+(cashMinor%1000000n).toString().padStart(6,'0');
  runningExpectedMilli+=(type==='buy'?-cashMinor:cashMinor);
  await db.query("insert into investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency,linked_cash_account_id) values($1,$2,$3,$4,'2024-08-02',$5,$6,1,$7,$7,'USD',$8)",[rid,u,invest,pf,type,symbol,oldPrice,bank]);
  events.push({id:rid,trade_date:'2024-08-02',trade_time:'09:00:'+String(rank).padStart(2,'0'),rank,type,quantity,price,cash_sar:cash,source_hash:createHash('sha256').update('synthetic-closed-'+symbol+'-'+rank).digest('hex')});
  if(rank<changes)expected_changes.push({id:rid,old_price:oldPrice,old_gross:oldPrice,new_price:price,new_gross:price});
  if(rank===0){
   const lot=id(sequence++);
   await db.query("insert into investment_cost_lots(id,user_id,portfolio_id,symbol,market,acquisition_date,quantity_remaining,cost_per_share,book_currency,source_transaction_id) values($1,$2,$3,$4,'US','2024-08-02',1,$5,'USD',$6)",[lot,u,pf,symbol,price,rid]);
   expected_lots.push({id:lot,source_transaction_id:rid,quantity_remaining:'1',cost_per_share:price,acquisition_date:'2024-08-02'});
  }
 }
 const versions=(await db.query("select jsonb_object_agg(id::text,updated_at) v from investment_transactions where symbol=$1",[symbol])).rows[0].v;
 larger.push({id:id(sequence++),account_id:invest,portfolio_id:pf,anchor_id:iAnchor,expected_cash:'196.17',symbol,events,expected_versions:versions,reference_fx:'3.75',statement_evidence_hash:createHash('sha256').update('synthetic-reviewed-statement').digest('hex'),prior_audit_id:null,expected_changes,expected_lots,expected_old_realized:'9.99'});
}
const allEvents=larger.flatMap(p=>p.events), selected=new Set(allEvents.map(e=>e.id));
assert.equal(allEvents.length,70);assert.equal(larger.flatMap(p=>p.expected_changes).length,13);assert.equal(larger.flatMap(p=>p.expected_lots).length,5);
const getScope=async()=>(await db.query('select public.read_exact_execution_evidence_scope($1) r',[pf])).rows[0].r;
const inputRows=async()=>(await db.query(`select id,account_id as "accountId",portfolio_id as "portfolioId",date,type,symbol,total,quantity,price from investment_transactions where account_id=$1`,[invest])).rows.filter(x=>selected.has(x.id));
const replay=async()=>projectExactHistoricalSettlement({accountId:invest,transactions:await inputRows(),tradeScopes:[{accountId:invest,scope:await getScope()}]});
const beforeSnapshot=await snap(), newBatch=id(sequence++), reverseBatch=id(sequence++);
const beforeRoi=JSON.stringify((await db.query("select * from fixture_dated_roi")).rows);
await db.exec("set role authenticated; set app.uid='"+u+"';");
assert.equal((await replay()).coverage,'unavailable','mismatched gross is not accepted as verified pre-correction');
await assert.rejects(db.query("select public.apply_exact_closed_monetary_batch($1,$2::jsonb) r",[newBatch,JSON.stringify([...larger.slice(0,4),{...larger[4],expected_lots:[]}])]),/Lot scope changed/);
assert.equal(await snap(),beforeSnapshot);
const preReview=(await db.query("select public.preview_exact_closed_monetary_batch($1,$2::jsonb) r",[newBatch,JSON.stringify(larger)])).rows[0].r;assert.equal(preReview.rows,5);assert.equal(preReview.results.reduce((n,x)=>n+x.executions,0),70);assert.equal(preReview.results.reduce((n,x)=>n+x.monetary_changes,0),13);assert.equal(preReview.results.reduce((n,x)=>n+x.lot_closures,0),5);assert.equal(await snap(),beforeSnapshot);
const newResult=(await db.query("select public.apply_exact_closed_monetary_batch($1,$2::jsonb) r",[newBatch,JSON.stringify(larger)])).rows[0].r;
assert.equal(newResult.rows,5);assert.equal(newResult.historical_cash_bridge,'unavailable');
const afterReplay=await replay(), native=afterReplay.verifiedTradeSettlementSubtotal.SAR;
assert.equal(afterReplay.verifiedRowCount,70);
assert.equal(BigInt(native.numerator)*1000000n,runningExpectedMilli*BigInt(native.denominator),'actual source signed native SAR preserved exactly');
assert.equal(afterReplay.closingBalance,'unavailable_without_independent_complete_cutoff');
const beforeObj=JSON.parse(beforeSnapshot),afterObj=JSON.parse(await snap());
assert.deepEqual(beforeObj.accounts,afterObj.accounts);
let changed=0;for(const old of beforeObj.trades){const next=afterObj.trades.find(t=>t.id===old.id); assert.ok(next); if(selected.has(old.id)){assert.equal(next.linked_cash_account_id,old.linked_cash_account_id);assert.equal(next.quantity,old.quantity);if(old.price!==next.price||old.total!==next.total)changed++;const {price:op,total:ot,...or}=old,{price:np,total:nt,...nr}=next;assert.deepEqual(or,nr);}else assert.deepEqual(old,next);}
assert.equal(changed,13);
assert.equal(afterObj.lots.filter(l=>l.symbol.startsWith('SYNTH')&&l.quantity_remaining===0).length,5);
assert.equal(afterObj.lots.length,beforeObj.lots.length);
await assert.rejects(db.query("select public.revoke_exact_execution_evidence_batch($1,$2::uuid[])",[id(sequence++),larger.map(p=>p.id)]),/complete monetary correction reversal/);
assert.equal((await db.query("select public.reverse_exact_closed_monetary_batch($1,$2,$3,$4) r",[reverseBatch,newBatch,iAnchor,'196.17'])).rows[0].r.rows,5);
assert.equal(await snap(),beforeSnapshot);
assert.equal((await replay()).coverage,'unavailable');
await db.exec("reset role");assert.equal(JSON.stringify((await db.query("select * from fixture_dated_roi")).rows),beforeRoi);
console.log('PASS synthetic five/70 source events with 70 retained linked cash attributions, exactly 13 gross changes, 5 lot closures, exact signed native settlement, pre/post missing-evidence gate, atomic rollback/revocation/reversal, unchanged financial balances and dated ROI.');
await db.close();
