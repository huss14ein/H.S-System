import {chromium} from '@playwright/test';import {createServer} from 'vite';import react from '@vitejs/plugin-react';
import {PGlite} from '@electric-sql/pglite';import assert from 'node:assert/strict';import {readFileSync} from 'node:fs';import {build} from 'esbuild';
const bundle=await build({entryPoints:['services/exactGroupedHistoricalSettlement.ts'],bundle:true,platform:'node',format:'esm',write:false});
const {projectGroupedHistoricalSettlement}=await import('data:text/javascript;base64,'+Buffer.from(bundle.outputFiles[0].contents).toString('base64'));
const db=new PGlite();const u='11111111-1111-4111-8111-111111111111',v='22222222-2222-4222-8222-222222222222',a='33333333-3333-4333-8333-333333333333',pf='44444444-4444-4444-8444-444444444444',anchor='55555555-5555-4555-8555-555555555555',ver='2025-01-01T00:00:00Z';
await db.exec(`
create role anon;create role authenticated;create role service_role;create schema auth;create table auth.users(id uuid primary key);
create function auth.uid() returns uuid language sql as $$select nullif(current_setting('app.uid',true),'')::uuid$$;grant usage on schema auth to authenticated,anon,service_role;grant execute on function auth.uid() to authenticated,anon,service_role;
insert into auth.users values('${u}'),('${v}');
create table public.users(id uuid primary key,role text,approved bool,signup_rejected bool);insert into public.users values('${u}','Admin',true,false),('${v}','Restricted',true,false);
create table public.accounts(id uuid primary key,user_id uuid,type text,currency text,balance numeric,owner text);insert into public.accounts values('${a}','${u}','Investment','SAR',432.17,null);
create table public.investment_portfolios(id uuid primary key,user_id uuid,account_id uuid,currency text,owner text);insert into public.investment_portfolios values('${pf}','${u}','${a}','USD',null);
create table public.reconciliation_adjustments(id uuid primary key,user_id uuid,entity_type text,entity_id uuid,effective_date date,mechanism text,status text,reversed_by_adjustment_id uuid,actual_value numeric);insert into public.reconciliation_adjustments values('${anchor}','${u}','account','${a}',timezone('Asia/Riyadh',now())::date,'reconcile_balance','noop',null,432.17);
create table public.period_locks(user_id uuid,year_month text);
create table public.investment_transactions(id uuid primary key,user_id uuid,account_id uuid,portfolio_id uuid,symbol text,type text,date text,total numeric,currency text,quantity numeric,price numeric,updated_at timestamptz,note text,idempotency_key text);
create table public.transactions(id uuid primary key,user_id uuid,amount numeric);
create table public.broker_statement_snapshots(id uuid primary key,user_id uuid,portfolio_id uuid,capital numeric,market_value numeric);
create table public.verified_trade_history_repairs(id uuid primary key,user_id uuid,portfolio_id uuid);
create table public.holdings(id uuid primary key,user_id uuid,portfolio_id uuid,quantity numeric);
create table public.investment_cost_lots(id uuid primary key,user_id uuid,portfolio_id uuid,quantity numeric);
create function public.verified_bundle_capital(p_account uuid,p_currency text) returns numeric language sql stable as $$select coalesce(sum(case when type='deposit' then total when type='withdrawal' then -total else 0 end),0) from public.investment_transactions where account_id=p_account and currency=p_currency and coalesce(note,'') not like 'reconciliation:%'$$;
`);
await db.exec(readFileSync('supabase/migrations/20261223161204_verified_native_nontrade_evidence.sql','utf8'));
await db.exec(readFileSync('supabase/migrations/20261223180231_verified_native_capital_membership.sql','utf8'));
await db.exec("alter table investment_transactions add column created_at timestamptz;alter table investment_transactions add column linked_cash_account_id uuid;alter table transactions add column date date;alter table transactions add column type text;alter table transactions add column status text;alter table transactions add column \"accountId\" uuid;alter table transactions add column \"transferRole\" text;alter table transactions add column \"transferGroupId\" text;alter table transactions add column updated_at timestamptz;");
await db.exec(readFileSync('supabase/migrations/20261223180330_verified_native_capital_dual_date_alias.sql','utf8'));

const bank='66666666-6666-4666-8666-666666666666';await db.query("insert into accounts values($1,$2,'Checking','SAR',5000,null)",[bank,u]);
const events=[];const txs=[];
for(let i=0;i<4;i++){
 const date='2025-0'+(i+1)+'-11',book='2025-0'+(i+1)+'-12',bDate=i%2===0?date:book,amt=String((i+1)*12.125),legacy=crypto.randomUUID(),bankId=crypto.randomUUID(),group=crypto.randomUUID(),timestamp=book+'T11:23:10.123456Z';
 await db.query('insert into investment_transactions(id,user_id,account_id,portfolio_id,symbol,type,date,total,currency,quantity,price,updated_at,note,idempotency_key,created_at,linked_cash_account_id) values($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15,$16)',[legacy,u,a,pf,'CASH','deposit',book,amt,'SAR','0','0',timestamp,null,null,timestamp,bank]);
 await db.query('insert into transactions(id,user_id,amount,date,type,status,"accountId","transferRole","transferGroupId",updated_at) values($1,$2,$3,$4,$5,$6,$7,$8,$9,$10)',[bankId,u,'-'+amt,book,'expense','Approved',bank,'principal_out',group,timestamp]);
 events.push({id:crypto.randomUUID(),source_hash:String(i+1).padStart(64,'a'),bank_source_hash:String(i+1).padStart(64,'b'),source_date:date,source_time:'11:00:00',bank_statement_date:bDate,bank_statement_time:'11:00:30',book_date:book,amount_sar:amt,legacy_id:legacy,bank_id:bankId,expected_portfolio_id:pf,expected_legacy_created_at:timestamp,expected_legacy_updated_at:timestamp,expected_bank_updated_at:timestamp,bank_account_id:bank,bank_transfer_group:group});
 txs.push({id:legacy,date:book,type:'deposit',total:amt,currency:'SAR',symbol:'CASH',accountId:a,portfolioId:pf});
}
const plan={id:crypto.randomUUID(),account_id:a,anchor_id:anchor,expected_cash:'432.17',scope_kind:'reviewed_dual_date_native_capital_alias',source_currency:'SAR',events,manifest_hash:'c'.repeat(64)};
const fp=async()=>{await db.exec('reset role');try{return (await db.query("select (select jsonb_agg(to_jsonb(x) order by id) from investment_transactions x) investments,(select jsonb_agg(to_jsonb(x) order by id) from transactions x) bank,(select jsonb_agg(to_jsonb(x) order by id) from accounts x) accounts,public.verified_bundle_capital($1,'SAR')::text capital",[a])).rows[0];}finally{await db.exec('set role authenticated');}};
await db.exec(`set role authenticated;select set_config('app.uid','${u}',false)`);
const rpc=async(name,args)=>Object.values((await db.query('select public.'+name+'('+args.map((_,i)=>'$'+(i+1)).join(',')+') as r',args)).rows[0])[0];
const preview=x=>rpc('preview_native_capital_alias',[JSON.stringify(x)]),commit=x=>rpc('commit_native_capital_alias',[JSON.stringify(x)]),read=()=>rpc('read_native_capital_alias',[a]);
const project=aliases=>projectGroupedHistoricalSettlement({accountId:a,transactions:txs,tradeScopes:[],groupScopes:[],nativeScopes:[],capitalScopes:aliases?[aliases]:[]});

const original=await fp();let browser,server,commits=0,previews=0,revokes=0;
process.env.VITE_SUPABASE_URL='http://127.0.0.1:54321';process.env.VITE_SUPABASE_ANON_KEY='synthetic-key-no-production';
try{
 server=await createServer({configFile:false,plugins:[react()],server:{host:'127.0.0.1',port:5199,strictPort:true}});await server.listen();
 browser=await chromium.launch({executablePath:process.env.FINOVA_TEST_CHROMIUM||undefined,headless:true,args:['--no-sandbox']});const page=await browser.newPage({viewport:{width:375,height:812}});
 await page.route('http://127.0.0.1:54321/**',async route=>{
  const req=route.request(),url=new URL(req.url()),headers={'access-control-allow-origin':'*','access-control-allow-headers':'*','access-control-allow-methods':'GET,POST,OPTIONS','content-type':'application/json'};
  if(req.method()==='OPTIONS')return route.fulfill({status:204,headers});
  try{const q=req.postDataJSON();let result;if(url.pathname.endsWith('/rpc/preview_native_capital_alias')){previews++;result=await preview(q.p);}else if(url.pathname.endsWith('/rpc/commit_native_capital_alias')){commits++;result=await commit(q.p);}else if(url.pathname.endsWith('/rpc/read_native_capital_alias')){result=await read();}else if(url.pathname.endsWith('/rpc/revoke_native_capital_alias')){revokes++;result=await rpc('revoke_native_capital_alias',[q.p_id,q.p_anchor,q.p_expected_cash,q.p_reason]);}else throw Error('Unexpected synthetic RPC');
   await route.fulfill({status:200,headers,body:JSON.stringify(result)});}catch(e){await route.fulfill({status:400,headers,body:JSON.stringify({message:String(e.message)})});}
 });
 await page.goto('http://127.0.0.1:5199/e2e/fixtures/native-capital-alias.html');
 const panel=page.locator('[aria-label="Verified dual-date native external-capital source membership"]');await panel.locator('summary').click();await panel.getByLabel('Owned SAR broker').selectOption(a);
 const upload=x=>panel.locator('input[type=file]').setInputFiles({name:'reviewed.json',mimeType:'application/json',buffer:Buffer.from(JSON.stringify(x))});
 await upload({...plan,rawPrivate:'blocked'});await panel.getByText('Invalid or mismatched sanitized dual-date plan.',{exact:false}).waitFor();assert.equal(previews,0);
 await upload(plan);await panel.getByRole('button',{name:'Preview dual-date aliases'}).click();await panel.getByText('Verified dual-date source membership preview. Nothing posted.',{exact:true}).waitFor();
 await panel.getByText('Broker source 2025-01-11 · bank statement 2025-01-11 · unchanged book 2025-01-12',{exact:false}).waitFor();assert.deepEqual(await fp(),original);
 await page.getByRole('button',{name:'Toggle privacy'}).click();assert.ok(!(await panel.innerText()).includes('2025-01-11'));await page.getByRole('button',{name:'Toggle privacy'}).click();
 for(const width of [375,390]){await page.setViewportSize({width,height:812});assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth<=window.innerWidth),true);}
 await panel.getByRole('button',{name:'Commit reviewed dual-date aliases'}).click();await page.getByRole('button',{name:'Cancel',exact:true}).click();assert.equal(commits,0);
 await panel.getByRole('button',{name:'Commit reviewed dual-date aliases'}).click();await page.getByRole('button',{name:'Commit reviewed source aliases',exact:true}).click();await panel.getByText('Reviewed dual-date source membership committed.',{exact:false}).waitFor();assert.equal(commits,1);assert.deepEqual(await fp(),original);
 await panel.getByRole('button',{name:'Read active dual-date aliases'}).click();await panel.getByText('Verified active source aliases: 4',{exact:true}).waitFor();assert.equal(project(await read()).verifiedRowCount,4);
 await panel.getByLabel('Reviewed batch').selectOption(plan.id);await panel.getByLabel('Current cash anchor ID').fill(anchor);await panel.getByLabel('Exact available SAR cash').fill('432.17');await panel.getByLabel('Reviewed revocation reason').fill('Synthetic source alias review');
 await panel.getByRole('button',{name:'Revoke reviewed dual-date aliases'}).click();await page.getByRole('button',{name:'Revoke source aliases',exact:true}).click();await panel.getByText('Reviewed source aliases revoked.',{exact:true}).waitFor();assert.equal(revokes,1);assert.deepEqual(await fp(),original);
 await page.getByRole('button',{name:'Switch role'}).click();assert.equal(await panel.count(),0);
 console.log('PASS actual synthetic mobile exact dual-date source alias preview/cancel/commit/read/revoke, three dates retained, privacy, financial invariants unchanged');
}finally{await browser?.close();await server?.close();await db.close();}
