import {PGlite} from '@electric-sql/pglite';
import {readFileSync} from 'node:fs';
import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import {build} from 'esbuild';
const compiled=await build({entryPoints:['services/exactHistoricalSettlement.ts'],bundle:true,platform:'node',format:'esm',write:false});
const {projectExactHistoricalSettlement}=await import('data:text/javascript;base64,'+Buffer.from(compiled.outputFiles[0].contents).toString('base64'));
const compiledGroup=await build({entryPoints:['services/exactGroupedHistoricalSettlement.ts'],bundle:true,platform:'node',format:'esm',write:false});
const {projectGroupedHistoricalSettlement}=await import('data:text/javascript;base64,'+Buffer.from(compiledGroup.outputFiles[0].contents).toString('base64'));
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

await db.exec(readFileSync('./supabase/migrations/20261223161000_exact_equivalent_group_source_evidence.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261223161100_exact_native_sar_source_evidence.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261223161201_exact_group_native_settlement_reader.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261223161204_verified_native_nontrade_evidence.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261223161231_exact_group_singleton_date_correction.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261223161232_exact_open_group_singleton_monetary_preview.sql','utf8'));
const id=n=>'30000000-0000-0000-0000-'+String(n).padStart(12,'0');
let seq=1;const next=()=>id(seq++);
const sh=x=>createHash('sha256').update('synthetic-integrated-'+x).digest('hex');
const insertHolding=async(symbol,quantity='0',realized='0')=>db.query("insert into holdings values($1,$2,$3,$4,$5,0,0,0,$6,0)",[next(),u,pf,symbol,quantity,realized]);
const trade=async(symbol,d,side,q,p,total=p)=>{const tid=next();await db.query("insert into investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency) values($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,'USD')",[tid,u,invest,pf,d,side,symbol,q,p,total]);return tid};
const versions=async s=>(await db.query("select jsonb_object_agg(id::text,updated_at) v from investment_transactions where user_id=$1 and portfolio_id=$2 and symbol=$3",[u,pf,s])).rows[0].v;
const common=async symbol=>({id:next(),account_id:invest,portfolio_id:pf,anchor_id:iAnchor,expected_cash:'196.17',symbol,expected_versions:await versions(symbol),statement_evidence_hash:sh('statement')});
const source=(id,symbol,date,rank,type,quantity,price,cash_sar)=>({id,trade_date:date,trade_time:'09:00:'+String(rank).padStart(2,'0'),rank,type,quantity,price,cash_sar,source_hash:sh(symbol+'-'+rank)});
const ordinary=[],closed=[],groups=[];
for(let i=0;i<37;i++){
 const symbol='ORD'+String(i).padStart(2,'0');await insertHolding(symbol);
 const b=await trade(symbol,'2024-05-01','buy','1','10'),s=await trade(symbol,'2024-05-01','sell','1','11.125');
 ordinary.push({...await common(symbol),reference_fx:'3.75',prior_audit_id:null,events:[source(b,symbol,'2024-05-01',0,'buy','1','10','37.5'),source(s,symbol,'2024-05-01',1,'sell','1','11.125','41.71875')]});
}
for(let i=0;i<5;i++){
 const symbol='CLOSED'+i;await insertHolding(symbol,'0','1.11');
 const b=await trade(symbol,'2024-06-01','buy','1','10'),s=await trade(symbol,'2024-06-01','sell','1','10');
 const lot=next();await db.query("insert into investment_cost_lots(id,user_id,portfolio_id,symbol,market,acquisition_date,quantity_remaining,cost_per_share,book_currency,source_transaction_id) values($1,$2,$3,$4,'US','2024-06-01',1,10.005,'USD',$5)",[lot,u,pf,symbol,b]);
 closed.push({...await common(symbol),reference_fx:'3.75',prior_audit_id:null,events:[source(b,symbol,'2024-06-01',0,'buy','1','10.005','37.51875'),source(s,symbol,'2024-06-01',1,'sell','1','10','37.500001')],expected_changes:[{id:b,old_price:'10',old_gross:'10',new_price:'10.005',new_gross:'10.005'}],expected_lots:[{id:lot,source_transaction_id:b,quantity_remaining:'1',cost_per_share:'10.005',acquisition_date:'2024-06-01'}],expected_old_realized:'1.11'});
}
for(let i=0;i<3;i++){
 const symbol='GROUP'+i;await insertHolding(symbol);
 const b1=await trade(symbol,'2024-07-01','buy','2','7.125','14.25'),b2=await trade(symbol,'2024-07-01','buy','2','7.125','14.25'),s=await trade(symbol,i===1?'2024-07-02':'2024-07-01','sell','4','8',i===2?'32.01':'32');
 const e1=source(next(),symbol,'2024-07-01',0,'buy','2','7.125','53.4375'),e2=source(next(),symbol,'2024-07-01',1,'buy','2','7.125','53.4375'),e3=source(next(),symbol,'2024-07-01',2,'sell','4','8','120');
 groups.push({...await common(symbol),reference_fx:'3.75',events:[e1,e2,e3],groups:[{id:next(),source_ids:[e1.id,e2.id],legacy_ids:[b1,b2]},{id:next(),source_ids:[e3.id],legacy_ids:[s]}]});
}
const ns='9988';await insertHolding(ns);const nb=await trade(ns,'2024-08-01','buy','2','4','8'),nt=await trade(ns,'2024-08-02','sell','2','4','8'),ne=[source(next(),ns,'2024-08-01',0,'buy','2','9.125','18.25'),source(next(),ns,'2024-08-02',1,'sell','2','11.25','22.50')];
const nc=await common(ns);delete nc.statement_evidence_hash;
const nativePlan={...nc,isin:'SA00SYNTH001',venue:'SAUDI_EXCHANGE',price_currency:'SAR',cash_currency:'SAR',statement_hash:sh('native statement'),identity_hash:sh('native identity'),events:ne,legacy_links:[{source_id:ne[0].id,legacy_id:nb},{source_id:ne[1].id,legacy_id:nt}]};
for(let i=0;i<3;i++){const s='PENDING'+i;await insertHolding(s,'1');await trade(s,'2024-09-01','buy','1','10')}
await db.exec("set role authenticated;set app.uid='"+u+"'");
const scope=async()=>(await db.query('select public.read_exact_execution_evidence_scope($1) r',[pf])).rows[0].r;
const read=async()=>buildExactVerifiedRealizedProjection(await scope());
const snap=async()=>JSON.stringify((await db.query("select (select jsonb_agg(to_jsonb(t) order by id) from investment_transactions t where user_id=auth.uid()) trades,(select jsonb_agg(to_jsonb(h) order by id) from holdings h where user_id=auth.uid()) holdings,(select jsonb_agg(to_jsonb(l) order by id) from investment_cost_lots l where user_id=auth.uid()) lots,(select jsonb_agg(to_jsonb(a) order by id) from accounts a where user_id=auth.uid()) accounts")).rows[0]);
const initial=await snap();
for(const batch of [ordinary.slice(0,25),ordinary.slice(25)])assert.equal((await db.query('select public.commit_exact_execution_evidence_batch($1::jsonb) r',[JSON.stringify(batch)])).rows[0].r.ok,true);
assert.equal(await snap(),initial);assert.equal((await read()).verifiedCount,37);assert.equal((await read()).totalSymbols,49);
const closedBatch=next();
assert.equal((await db.query('select public.preview_exact_closed_monetary_batch($1,$2::jsonb) r',[closedBatch,JSON.stringify(closed)])).rows[0].r.rows,5);assert.equal(await snap(),initial);
assert.equal((await db.query('select public.apply_exact_closed_monetary_batch($1,$2::jsonb) r',[closedBatch,JSON.stringify(closed)])).rows[0].r.rows,5);
assert.equal((await read()).verifiedCount,42);assert.equal((await read()).totalSymbols,49);
const closedProof=(await scope()).symbols.filter(x=>x.symbol.startsWith('CLOSED')),afterClosed=await snap();
await assert.rejects(db.query('select public.preview_exact_equivalent_group_batch($1::jsonb) r',[JSON.stringify([{...groups[0],events:[{...groups[0].events[0],source_hash:closed[0].events[0].source_hash},...groups[0].events.slice(1)]}])]),/Source date, lock or overlap invalid/);
await assert.rejects(db.query('select public.preview_exact_native_sar_source_evidence($1::jsonb) r',[JSON.stringify({...nativePlan,events:[{...nativePlan.events[0],source_hash:closed[1].events[0].source_hash},nativePlan.events[1]]})]),/Source date, lock or overlap invalid/);
assert.equal((await db.query('select public.preview_exact_equivalent_group_batch($1::jsonb) r',[JSON.stringify(groups)])).rows[0].r.rows,3);assert.equal(await snap(),afterClosed);
assert.equal((await db.query('select public.commit_exact_equivalent_group_batch($1::jsonb) r',[JSON.stringify(groups)])).rows[0].r.rows,3);
assert.equal((await db.query('select public.preview_exact_native_sar_source_evidence($1::jsonb) r',[JSON.stringify(nativePlan)])).rows[0].r.currency,'SAR');
assert.equal((await db.query('select public.commit_exact_native_sar_source_evidence($1::jsonb) r',[JSON.stringify(nativePlan)])).rows[0].r.currency,'SAR');
assert.equal(await snap(),afterClosed);const allScope=await scope(),p=buildExactVerifiedRealizedProjection(allScope);
assert.equal(p.verifiedCount,43);assert.equal(p.totalSymbols,49);
assert.deepEqual(allScope.symbols.filter(x=>x.symbol.startsWith('CLOSED')),closedProof);
assert.equal(allScope.symbols.find(x=>x.symbol==='GROUP1').state,'incomplete');assert.equal(allScope.symbols.find(x=>x.symbol==='GROUP2').state,'incomplete');
assert.equal(allScope.symbols.find(x=>x.symbol===ns).nativeSarSource.currency,'SAR');
assert.equal(allScope.symbols.find(x=>x.symbol===ns).state,'incomplete');
const groupSource=(await db.query('select public.read_exact_equivalent_group_settlement_scope($1) r',[pf])).rows[0].r;
const nativeSource=(await db.query('select public.read_exact_native_sar_settlement_scope($1) r',[pf])).rows[0].r;
assert.equal(groupSource.groups.length,6);assert.equal(groupSource.groups.flatMap(g=>g.sourceEvents).length,9);
assert.equal(nativeSource.facts.length,2);assert.equal(nativeSource.facts[0].cashCurrency,'SAR');assert.equal(nativeSource.facts[0].authority,'immutable_native_sar_source');
assert.equal(nativeSource.facts[0].legacyId,nb);assert.equal(nativeSource.facts[0].grossPriceBasisSar,'18.250');assert.equal(nativeSource.facts[0].cashAmount,'18.25');
assert.equal(groupSource.isAccountClosingBalance,false);assert.equal(nativeSource.isAccountClosingBalance,false);

const tx=(await db.query('select id,account_id as "accountId",portfolio_id as "portfolioId",date,type,symbol,total,quantity,price from investment_transactions where account_id=$1',[invest])).rows;
const settled=projectExactHistoricalSettlement({accountId:invest,transactions:tx,tradeScopes:[{accountId:invest,scope:allScope}]});
assert.equal(settled.verifiedRowCount,84);assert.equal(settled.closingBalance,'unavailable_without_independent_complete_cutoff');
const composed=projectGroupedHistoricalSettlement({accountId:invest,transactions:tx,tradeScopes:[{accountId:invest,scope:allScope}],groupScopes:[groupSource],nativeScopes:[nativeSource]});
assert.equal(composed.verifiedRowCount,94);assert.equal(composed.groupedLegacyRowsVerified,10);assert.equal(composed.missingRowIds.length,4);
const sourceSar=composed.verifiedNativeSubtotal.SAR,baseSar=settled.verifiedNativeSubtotal.SAR;assert.equal((BigInt(sourceSar.numerator)*BigInt(baseSar.denominator)-BigInt(baseSar.numerator)*BigInt(sourceSar.denominator))*8n,-611n*BigInt(sourceSar.denominator)*BigInt(baseSar.denominator));assert.deepEqual(composed.verifiedNativeSubtotal.USD,settled.verifiedNativeSubtotal.USD);
assert.equal(composed.verifiedNativeTrades.length,2);assert.equal(composed.verifiedNativeTrades[0].legacyId,nb);assert.equal(composed.verifiedNativeTrades[0].sourceGrossSar,'18.250');
assert.equal(composed.closingBalance,'unavailable_without_independent_complete_cutoff');assert.equal(composed.notPortfolioRoi,true);
const conflict=structuredClone(groupSource);conflict.groups[0].sourceEvents[0].sourceHash=closed[0].events[0].source_hash;
const invalid=projectGroupedHistoricalSettlement({accountId:invest,transactions:tx,tradeScopes:[{accountId:invest,scope:allScope}],groupScopes:[conflict],nativeScopes:[nativeSource]});assert.ok(invalid.verifiedRowCount<94);assert.ok(invalid.missingRowIds.includes(closed[0].events[0].id));
console.log('PASS exact source settlement composition with 94/98 source movements, source date-only mismatch missing, gross mismatch source settlement eligible, native gross SAR separately bound, cross-ordinary duplicate fails closed');

await assert.rejects(db.query('select public.revoke_exact_execution_evidence_batch($1,$2::uuid[])',[next(),closed.map(p=>p.id)]),/complete monetary correction reversal/);
assert.equal((await db.query('select public.reverse_exact_closed_monetary_batch($1,$2,$3,$4) r',[next(),closedBatch,iAnchor,'196.17'])).rows[0].r.rows,5);
assert.equal((await read()).verifiedCount,38);assert.equal((await read()).totalSymbols,49);
assert.equal((await scope()).symbols.find(x=>x.symbol==='GROUP0').state,'verified_gross_basis');
assert.equal((await scope()).symbols.find(x=>x.symbol===ns).nativeSarSource.currency,'SAR');

await db.exec('reset role');
const open='OPENMONEY';await insertHolding(open,'6','0');
await db.query("update holdings set avg_cost=3.7083,current_price=4,current_value=24,unrealized_pnl=1.7502 where user_id=$1 and portfolio_id=$2 and symbol=$3",[u,pf,open]);
const openB=[await trade(open,'2024-10-01','buy','2','4','8'),await trade(open,'2024-10-01','buy','2','4','8'),await trade(open,'2024-10-02','buy','2','3.1234','6.25')];
const openE=[source(next(),open,'2024-10-01',0,'buy','2','4','30'),source(next(),open,'2024-10-01',1,'buy','2','4','30'),source(next(),open,'2024-10-02',2,'buy','2','3.1234','23.4375')];
const openLots=[];for(let i=0;i<3;i++){const lid=next();openLots.push(lid);await db.query("insert into investment_cost_lots(id,user_id,portfolio_id,symbol,market,acquisition_date,quantity_remaining,cost_per_share,book_currency,source_transaction_id) values($1,$2,$3,$4,'US',$5,2,$6,'USD',$7)",[lid,u,pf,open,i===2?'2024-10-02':'2024-10-01',i===2?'3.125':'4',openB[i]]);}
const groupId=next(),singleId=next();
const openPlan={...await common(open),reference_fx:'3.75',events:openE,groups:[{id:groupId,source_ids:[openE[0].id,openE[1].id],legacy_ids:[openB[0],openB[1]]},{id:singleId,source_ids:[openE[2].id],legacy_ids:[openB[2]]}]};
const expected_lot=(await db.query('select to_jsonb(l) r from investment_cost_lots l where id=$1',[openLots[2]])).rows[0].r;
const expected_holding=(await db.query('select to_jsonb(h) r from holdings h where user_id=$1 and portfolio_id=$2 and symbol=$3',[u,pf,open])).rows[0].r;
await db.exec("set role authenticated;set app.uid='"+u+"'");
assert.equal((await db.query('select public.commit_exact_equivalent_group_batch($1::jsonb) r',[JSON.stringify([openPlan])])).rows[0].r.results[0].ledger_field_difference_count,1);
const openBefore=await snap(),openReview={commit_id:openPlan.id,group_id:singleId,anchor_id:iAnchor,expected_cash:'196.17',expected_lot,expected_holding};
const moneyPreview=async(p)=>(await db.query('select public.preview_exact_open_group_singleton_monetary($1) r',[JSON.stringify(p)])).rows[0].r;
await assert.rejects(moneyPreview({...openReview,group_id:groupId}),/Unique source singleton/);
const m=await moneyPreview(openReview);assert.equal(m.ok,true);assert.equal(m.source_gross_usd,'6.2468');assert.equal(m.actual_source_cash_sar,'-23.4375');assert.equal(m.cash_delta,'0');assert.equal(m.financial_mutation,false);assert.equal(m.fee_inferred,false);
assert.equal(m.exact_open_basis_usd,'22.2468');assert.deepEqual(m.exact_wac_fraction,{numerator:'18539',denominator:'5000'});
assert.equal(await snap(),openBefore);
console.log('PASS exact open monetary singleton preview, actual settlement retained, full source basis, rational WAC, no fee/mark/cash mutation, ambiguous group rejected.');
await db.exec('reset role');
await db.exec(readFileSync('supabase/migrations/20261223161234_exact_open_group_singleton_monetary_write.sql','utf8'));
await db.exec("alter table public.corporate_action_events add column if not exists execution_date date,add column if not exists ratio_numerator numeric,add column if not exists ratio_denominator numeric;");
await db.exec('create table if not exists public.broker_statement_snapshots(id uuid primary key,user_id uuid,portfolio_id uuid,capital numeric,market_value numeric)');
await db.exec(readFileSync('./supabase/migrations/20261223161236_exact_split_source_evidence.sql','utf8'));
await db.exec(readFileSync('./supabase/migrations/20261223161237_exact_corporate_cash_source_evidence.sql','utf8'));

await db.exec("set role authenticated;set app.uid='"+u+"'");
const writeReview={...openReview,id:next()};
const apply=async(p)=>(await db.query('select public.commit_exact_open_group_singleton_monetary($1) r',[JSON.stringify(p)])).rows[0].r;
await assert.rejects(apply({...writeReview,expected_cash:'196.18'}));assert.equal(await snap(),openBefore);
const wrote=await apply(writeReview);assert.equal(wrote.financial_mutation,true);assert.equal(wrote.cash_delta,'0');
const after=await snap();assert.notEqual(after,openBefore);
assert.equal((await db.query('select total::text t from investment_transactions where id=$1',[openB[2]])).rows[0].t,'6.2468');
assert.equal((await db.query('select cost_per_share::text t from investment_cost_lots where id=$1',[openLots[2]])).rows[0].t,'3.1234');
assert.equal((await db.query('select avg_cost::text t from holdings where portfolio_id=$1 and symbol=$2',[pf,open])).rows[0].t,'3.7078000000000000');
assert.equal((await scope()).symbols.find(x=>x.symbol===open).state,'verified_gross_basis');
assert.equal((await db.query('select public.read_exact_equivalent_group_settlement_scope($1) r',[pf])).rows[0].r.groups.filter(g=>g.symbol===open).length,2);
assert.equal((await apply(writeReview)).already_recorded,true);assert.equal(await snap(),after);
await assert.rejects(db.query('select public.revoke_exact_equivalent_group_evidence($1,$2)',[openPlan.id,'Reviewed revocation']),/requires audited reversal/);assert.equal(await snap(),after);
const reverseReview={id:next(),correction_id:writeReview.id,anchor_id:iAnchor,expected_cash:'196.17',reason:'Restore reviewed original amount'};
const reverse=async(p)=>(await db.query('select public.reverse_exact_open_group_singleton_monetary($1) r',[JSON.stringify(p)])).rows[0].r;
await assert.rejects(reverse({...reverseReview,expected_cash:'196.18'}));assert.equal(await snap(),after);
assert.equal((await reverse(reverseReview)).source_only_restored,true);
assert.equal((await scope()).symbols.find(x=>x.symbol===open).state,'incomplete');
assert.equal((await reverse(reverseReview)).already_reversed,true);
assert.equal((await db.query('select total::text t from investment_transactions where id=$1',[openB[2]])).rows[0].r??(await db.query('select total::text t from investment_transactions where id=$1',[openB[2]])).rows[0].t,'6.25');
console.log('PASS exact monetary reversal, source-only restored and exact retry.');
console.log('PASS exact open monetary atomic correction, unchanged account/bank/other financial fingerprint, exact lot/gross/WAC, active source claim revocation blocked, exact retry.');
await db.close();console.log('PASS integrated 37+5+group/native 49-symbol synthetic coverage and five reversal; native settlement separate, immutable evidence and current financial invariants.');

