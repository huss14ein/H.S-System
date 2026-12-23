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
const groups=[];let k=0;
async function row(date,type,amount,portfolio=pf,note=null){const id=crypto.randomUUID();await db.query('insert into public.investment_transactions values($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14)',[id,u,a,portfolio,'CASH',type,date,amount,'SAR','0','0',ver,note,null]);return {id,expected_updated_at:ver,expected_portfolio_id:portfolio??''};}
async function group(date,type,amount,n=1){const source_hashes=[],legacy_members=[];for(let i=0;i<n;i++){source_hashes.push((++k).toString(16).padStart(64,'a'));legacy_members.push(await row(date,type,amount,i%2===0?pf:null));}groups.push({id:crypto.randomUUID(),date,type,amount_sar:amount,source_hashes,legacy_members});}
for(let i=1;i<=52;i++){const dt=new Date(Date.UTC(2025,0,i)).toISOString().slice(0,10);await group(dt,i>=46?'withdrawal':'deposit',i>=46?'5.25':'10.50');}
await group('2025-03-19','deposit','8.125',2);
await row('2025-04-01','deposit','100.25'); // intentionally missing statement source
await row('2025-04-02','withdrawal','9.99',pf,'reconciliation:reconcile_balance:synthetic'); // never capital
const plan={id:crypto.randomUUID(),account_id:a,anchor_id:anchor,expected_cash:'432.17',groups,scope_kind:'reviewed_exact_same_date_native_capital_membership',source_currency:'SAR',manifest_hash:'b'.repeat(64)};
const txs=(await db.query('select id,date,type,total::text,currency,symbol,account_id as "accountId",portfolio_id as "portfolioId",note from public.investment_transactions')).rows;
const fp=async()=>{await db.exec('reset role');try{return (await db.query("select (select jsonb_agg(to_jsonb(t) order by id) from investment_transactions t) rows,(select jsonb_agg(to_jsonb(a) order by id) from accounts a) accounts,public.verified_bundle_capital($1,'SAR')::text capital",[a])).rows[0];}finally{await db.exec('set role authenticated');}};
await db.exec(`set role authenticated;select set_config('app.uid','${u}',false)`);
const rpc=async(name,args)=>Object.values((await db.query('select public.'+name+'('+args.map((_,i)=>'$'+(i+1)).join(',')+') as r',args)).rows[0])[0];
const preview=x=>rpc('preview_native_capital_membership',[JSON.stringify(x)]),commit=x=>rpc('commit_native_capital_membership',[JSON.stringify(x)]),read=()=>rpc('read_native_capital_membership',[a]);
const project=capital=>projectGroupedHistoricalSettlement({accountId:a,transactions:txs,tradeScopes:[],groupScopes:[],nativeScopes:[],capitalScopes:capital?[capital]:[]});

const original=await fp();let browser,server,commits=0,previews=0,reads=0,revokes=0;
process.env.VITE_SUPABASE_URL='http://127.0.0.1:54321';process.env.VITE_SUPABASE_ANON_KEY='synthetic-key-no-production';
try{
 server=await createServer({configFile:false,plugins:[react()],server:{host:'127.0.0.1',port:5198,strictPort:true}});await server.listen();
 browser=await chromium.launch({executablePath:process.env.FINOVA_TEST_CHROMIUM||undefined,headless:true,args:['--no-sandbox']});const page=await browser.newPage({viewport:{width:375,height:812}});
 await page.route('http://127.0.0.1:54321/**',async route=>{
  const req=route.request(),url=new URL(req.url()),headers={'access-control-allow-origin':'*','access-control-allow-headers':'*','access-control-allow-methods':'GET,POST,OPTIONS','content-type':'application/json'};
  if(req.method()==='OPTIONS')return route.fulfill({status:204,headers});
  try{const q=req.postDataJSON();let result;
   if(url.pathname.endsWith('/rpc/preview_native_capital_membership')){previews++;result=await preview(q.p);}
   else if(url.pathname.endsWith('/rpc/commit_native_capital_membership')){commits++;result=await commit(q.p);}
   else if(url.pathname.endsWith('/rpc/read_native_capital_membership')){reads++;assert.equal(q.p_account,a);result=await read();}
   else if(url.pathname.endsWith('/rpc/revoke_native_capital_membership')){revokes++;result=await rpc('revoke_native_capital_membership',[q.p_id,q.p_anchor,q.p_expected_cash,q.p_reason]);}
   else throw Error('Unexpected synthetic network');
   await route.fulfill({status:200,headers,body:JSON.stringify(result)});
  }catch(e){await route.fulfill({status:400,headers,body:JSON.stringify({message:String(e.message)})});}
 });
 await page.goto('http://127.0.0.1:5198/e2e/fixtures/native-capital-membership.html');
 const panel=page.locator('[aria-label="Verified native external-capital source membership"]');await panel.locator('summary').click();await panel.getByLabel('Owned SAR investment account').selectOption(a);
 const upload=x=>panel.locator('input[type=file]').setInputFiles({name:'reviewed.json',mimeType:'application/json',buffer:Buffer.from(JSON.stringify(x))});
 await upload({...plan,rawPersonal:'blocked'});await panel.getByText('Invalid or mismatched sanitized capital plan.',{exact:false}).waitFor();assert.equal(previews,0);
 await upload(plan);await panel.getByRole('button',{name:'Preview exact source membership'}).click();await panel.getByText('Verified exact source groups: 53; source movements: 54.',{exact:true}).waitFor();
 await panel.getByText('Partial source subset, not ROI or closing cash.',{exact:false}).waitFor();assert.equal(previews,1);assert.deepEqual(await fp(),original);
 await page.getByRole('button',{name:'Toggle privacy'}).click();assert.ok(!(await panel.innerText()).includes('432.17'));await page.getByRole('button',{name:'Toggle privacy'}).click();
 for(const width of [375,390]){await page.setViewportSize({width,height:812});assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth<=window.innerWidth),true);}
 await panel.getByRole('button',{name:'Commit reviewed source membership'}).click();await page.getByRole('button',{name:'Cancel',exact:true}).click();assert.equal(commits,0);
 await panel.getByRole('button',{name:'Commit reviewed source membership'}).click();await page.getByRole('button',{name:'Commit exact source membership',exact:true}).click();await panel.getByText('Verified native capital source membership committed.',{exact:false}).waitFor();assert.equal(commits,1);assert.deepEqual(await fp(),original);
 await panel.getByRole('button',{name:'Read active native source membership'}).click();await panel.getByText('Active verified groups: 53; source movements: 54.',{exact:true}).waitFor();assert.equal(reads,1);assert.equal(project(await read()).capitalSourceLegacyRowsVerified,54);
 await panel.getByLabel('Reviewed batch for revocation').selectOption(plan.id);
 await panel.getByLabel('Current independently confirmed anchor ID').fill(anchor);await panel.getByLabel('Exact available SAR cash').fill('432.17');await panel.getByLabel('Reviewed revocation reason').fill('Synthetic source membership review');
 await panel.getByRole('button',{name:'Revoke reviewed source membership'}).click();await page.getByRole('button',{name:'Revoke source membership',exact:true}).click();await panel.getByText('Source membership revoked. No financial row changed.',{exact:true}).waitFor();assert.equal(revokes,1);assert.deepEqual(await fp(),original);assert.equal((await read()).groups.length,0);
 await page.getByRole('button',{name:'Switch role'}).click();assert.equal(await panel.count(),0);
 console.log('PASS actual synthetic mobile capital source membership preview/cancel/commit/read/revoke, 54 exact source members, privacy and financial invariants');
}finally{await browser?.close();await server?.close();await db.close();}
