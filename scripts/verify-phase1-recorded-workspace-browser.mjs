import {PGlite} from '@electric-sql/pglite';import {chromium} from 'playwright';import {existsSync,statSync} from 'node:fs';import {join,extname} from 'node:path';import assert from 'node:assert/strict';import {readFileSync} from 'node:fs';import {randomUUID} from 'node:crypto';const db=new PGlite(),u=randomUUID(),member=randomUUID(),account=randomUUID(),from=randomUUID(),to=randomUUID(),goal=randomUUID(),t1=randomUUID(),t2=randomUUID(),q=(s,a=[])=>db.query(s,a),one=async(s,a=[])=>Object.values((await q(s,a)).rows[0])[0];const role=async id=>{await db.exec('reset role');await q("select set_config('app.uid',$1,false)",[id]);await db.exec('set role authenticated');};const reset=()=>db.exec('reset role');
try{
await db.exec(`create role anon;create role authenticated;create role service_role;create schema auth;create table auth.users(id uuid primary key);create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('app.uid',true),'')::uuid$$;create table users(id uuid primary key,approved boolean,signup_rejected boolean,role text);create table accounts(id uuid primary key,user_id uuid,type text,currency text,owner text,balance numeric,name text);create table settings(id uuid primary key,user_id uuid,month_start_day int,budget_threshold numeric);create table budgets(id uuid primary key,user_id uuid,category text,year int,month int,period text,"limit" numeric,tier text,goal_id uuid,destination_account_id uuid);create table goals(id uuid primary key,user_id uuid,name text,target_amount numeric,current_amount numeric,deadline date);create table transactions(id uuid primary key,user_id uuid,"accountId" uuid,date date,amount numeric,type text,category text,budget_category text,"budgetCategory" text,status text,note text,currency text);create table budget_shares(owner_user_id uuid,shared_with_user_id uuid);create table period_locks(user_id uuid,year_month text);create table installment_plans(id uuid primary key,user_id uuid,status text,currency text,metadata jsonb);create table installments(id uuid primary key,plan_id uuid,due_date date,amount_minor text,status text,metadata jsonb);create table budget_shared_transactions(id uuid,owner_user_id uuid,contributor_user_id uuid,source_transaction_id uuid,budget_category text,amount numeric,status text,transaction_date date,created_at timestamptz);create table recurring_transactions(id uuid,user_id uuid,type text,category text);create table subscriptions(id uuid,user_id uuid,status text);create table recovered_recurring_bill_versions(id uuid,user_id uuid);create table recovered_recurring_bill_receipts(id uuid,user_id uuid);
create table synthetic_source_evidence(user_id uuid,kind text,proof jsonb);
create function read_my_complete_bank_economic_reconciliations() returns jsonb language sql stable security definer set search_path=public,auth,pg_catalog as $$select coalesce(jsonb_agg(proof),'[]') from synthetic_source_evidence where user_id=auth.uid() and kind='bank'$$;create function read_my_recovered_card_issuer_ledgers() returns jsonb language sql stable security definer set search_path=public,auth,pg_catalog as $$select coalesce(jsonb_agg(proof),'[]') from synthetic_source_evidence where user_id=auth.uid() and kind='card'$$;create function read_my_bnpl_lifecycle() returns jsonb language sql stable security definer set search_path=public,auth,pg_catalog as $$select '[]'::jsonb$$;create function read_my_recurring_bill_month(date) returns jsonb language sql stable security definer set search_path='' as $$select '[]'::jsonb$$;`);
await q("insert into auth.users values($1),($2)",[u,member]);await q("insert into users values($1,true,false,'Admin'),($2,true,false,'Restricted')",[u,member]);
await db.exec(readFileSync('supabase/test-only/finova_scheduled_job_controls.sql','utf8'));await db.exec(readFileSync('supabase/test-only/finova_source_threshold_alerts.sql','utf8'));await db.exec(readFileSync('supabase/test-only/finova_budget_reallocation.sql','utf8'));
const today=await one("select timezone('Asia/Riyadh',now())::date::text"),mo=await one("select (case when $1::date<finova_threshold_month_start($1::date,28) then finova_threshold_month_start((date_trunc('month',$1::date)-interval '1 month')::date,28) else finova_threshold_month_start($1::date,28) end)::text",[today]),y=+mo.slice(0,4),m=+mo.slice(5,7);await q("insert into accounts values($1,$2,'Checking','SAR',null,1000,'Synthetic Bank')",[account,u]);await q("insert into settings values($1,$2,28,90)",[randomUUID(),u]);await q("insert into synthetic_source_evidence values($1,'bank',$2::jsonb)",[u,JSON.stringify({account_id:account,status:'complete_source_account_economic_ledger',issuer_start:y+'-01-01',owner_cutoff:today,classification_open:false})]);
for(let i=1;i<=12;i++){await q("insert into budgets values($1,$2,'Entertainment',$3,$4,'monthly',1000,'Optional',null,null),($5,$2,'Groceries',$3,$4,'monthly',100,'Core',null,null),($6,$2,'Protected synthetic goal',$3,$4,'monthly',7777,'Optional',$7,null)",[i===m?from:randomUUID(),u,y,i,i===m?to:randomUUID(),randomUUID(),goal]);}
await q("insert into transactions values($1,$2,$3,$4::date,-200,'expense','Entertainment','Entertainment',null,'Approved',null,'SAR'),($5,$2,$3,$4::date,-150,'expense','Groceries','Groceries',null,'Approved',null,'SAR')",[t1,u,account,today,t2]);
const fingerprint=()=>one("select jsonb_build_object('accounts',(select jsonb_agg(to_jsonb(x) order by id) from accounts x),'transactions',(select jsonb_agg(to_jsonb(x) order by id) from transactions x),'goals',(select jsonb_agg(to_jsonb(x) order by id) from goals x),'protected',(select jsonb_agg(to_jsonb(x) order by id) from budgets x where category='Protected synthetic goal'))");
const tables=['assets','liabilities','goals','transactions','investment_portfolios','investment_transactions','budgets','watchlist','settings','zakat_payments','price_alerts','commodity_holdings','planned_trades','investment_plan','portfolio_universe','status_change_log','execution_logs','recurring_transactions','budget_requests','sukuk_positions','sukuk_payout_schedules','sukuk_payout_events','corporate_action_events','investment_cost_lots','reconciliation_adjustments','reconciliation_audit_events','reconciliation_runs','rewards_accounts','rewards_transactions','rewards_tx_links','rewards_lots','net_worth_snapshots','broker_statement_snapshots','notifications','installment_plans','financial_statements','holdings','accounts','budget_shared_transactions','budget_shares','categories','permissions','period_locks','subscriptions'];
await reset();for(const t of tables.filter(t=>!['budget_shared_transactions','budget_shares'].includes(t))){await db.exec('create table if not exists public."'+t+'"(id uuid,user_id uuid);alter table public."'+t+'" enable row level security;grant select on public."'+t+'" to authenticated;create policy local_scope on public."'+t+'" for select to authenticated using(user_id=auth.uid());');}
await db.exec('alter table users enable row level security;grant select on users to authenticated;create policy local_user on users for select to authenticated using(id=auth.uid());grant select on budget_shared_transactions,budget_shares to authenticated;alter table budget_shared_transactions enable row level security;create policy local_bst on budget_shared_transactions for select to authenticated using(owner_user_id=auth.uid() or contributor_user_id=auth.uid());alter table budget_shares enable row level security;create policy local_bs on budget_shares for select to authenticated using(owner_user_id=auth.uid() or shared_with_user_id=auth.uid());');
await db.exec("create table investment_journal_entries(id uuid primary key,user_id uuid not null,symbol text,entry_type text,body text not null,tags text[],created_at timestamptz not null default now());alter table investment_journal_entries enable row level security;grant select,insert on investment_journal_entries to authenticated;create policy research_owner on investment_journal_entries for all to authenticated using(user_id=auth.uid()) with check(user_id=auth.uid());");
let researchWrites=0;
const portfolioId=randomUUID(),holdingId=randomUUID(),tradeId=randomUUID(),unlinkedTradeId=randomUUID();const immutable=await fingerprint();const base=process.argv[2]??'http://127.0.0.1:5421',dist=process.argv[3]??'dist-budget-policy',mime={js:'application/javascript',css:'text/css',html:'text/html',svg:'image/svg+xml',json:'application/json',png:'image/png',woff2:'font/woff2'},jwt=p=>Buffer.from(JSON.stringify(p)).toString('base64url');
const browser=await chromium.launch({executablePath:process.env.FINOVA_CHROMIUM_PATH||'/tmp/chromium',headless:true,args:['--no-sandbox','--disable-dev-shm-usage']});let writes=0,scopeReads=0,previewCalls=0,applyCalls=0;let queue=Promise.resolve();
try{
for(const [mode,id,width] of [['owner',u,390],['owner',u,1280],['member',member,390],['member',member,1280],['privacy',u,390]]){
let researchTaReady=false;const page=await browser.newPage({viewport:{width,height:900}});if(mode==='privacy')await page.addInitScript(()=>localStorage.setItem('finova_mask_sensitive_v1','1'));const user={id,aud:'authenticated',role:'authenticated',email:'local-budget@localhost.invalid',email_confirmed_at:'2026-12-24T00:00:00Z',app_metadata:{provider:'email'},user_metadata:{},created_at:'2026-12-24T00:00:00Z'},exp=Math.floor(Date.now()/1000)+3600,token=jwt({alg:'HS256',typ:'JWT'})+'.'+jwt({sub:id,aud:'authenticated',role:'authenticated',exp,aal:'aal1'})+'.c3ludGhldGlj';
await page.route('**/*',route=>{const req=route.request(),url=new URL(req.url()),path=url.pathname;if(process.env.FINOVA_PHASE1B_RESEARCH_TEST==='1'&&url.origin==='https://finnhub.io'&&path==='/api/v1/stock/metric'&&['TEST','PEER'].includes(url.searchParams.get('symbol')))return route.fulfill({status:200,contentType:'application/json',headers:{'Access-Control-Allow-Origin':'*'},body:JSON.stringify({symbol:url.searchParams.get('symbol'),series:{annual:{testMetric:[{period:'2025-12-31',v:url.searchParams.get('symbol')==='TEST'?10:5},{period:'2023-12-31',v:0}]},quarterly:{testMetric:[{period:'2025-03-31',v:99}]}}})});if(url.origin!==base)return route.abort();const json=(b,status=200)=>route.fulfill({status,contentType:'application/json',body:JSON.stringify(b)});if(!path.startsWith('/auth/')&&!path.startsWith('/rest/')&&!path.startsWith('/functions/')){const f0=join(dist,decodeURIComponent(path)),f=existsSync(f0)&&statSync(f0).isFile()?f0:join(dist,'index.html');return route.fulfill({status:200,contentType:mime[extname(f).slice(1)]||'application/octet-stream',body:readFileSync(f)});}
const job=queue.then(async()=>{await role(id);try{
 if(path.startsWith('/auth/v1/token'))return json({access_token:token,token_type:'bearer',expires_in:3600,expires_at:exp,refresh_token:'local-refresh',user});if(path==='/auth/v1/user')return json(user);
 if(path==='/rest/v1/rpc/ensure_own_user_profile')return json((await q('select * from users')).rows[0]);if(path.startsWith('/rest/v1/rpc/')){const name=path.split('/').at(-1),v=req.postDataJSON()??{};
  if(name==='read_my_finova_ta_series'&&process.env.FINOVA_PHASE1B_RESEARCH_TEST==='1'){
    if(!researchTaReady||id!==u)return json([]);
    const iso=n=>new Date(n).toISOString().replace(/\.\d{3}Z$/,'Z'),now=Date.now();
    const mk=(symbol)=>{const id0=randomUUID(),sid='SYNTHETIC-'+symbol,bars=Array.from({length:65},(_,i)=>{const start=now-(65-i)*86400000,price=100+i;return {ordinal:String(i+1),session_date:iso(start).slice(0,10),start_at:iso(start),end_at:iso(start+3600000),currency:'USD',security_id:sid,closed:true,open:String(price),high:String(price+1),low:String(price-1),close:String(price),volume:'100'};});return {id:id0,digest:'a'.repeat(64),predecessor:null,identity:{symbol,exchange_mic:'XNYS',security_id:sid,currency:'USD',timezone:'America/New_York',instrument_type:'listed_equity'},interval:'1D',session:'regular',source_kind:'synthetic_test_only',provider:{name:'Synthetic test fixture',source_url:'https://example.invalid'},observed_at:iso(now-60000),cutoff_at:bars.at(-1).end_at,next_expected_complete_at:iso(now+86400000),adjustment:{price_basis:'unadjusted_no_split_in_scope',volume_basis:'native_reported',effective_through:bars.at(-1).session_date,corporate_actions:[]},bar_count:bars.length,bars,source_complete:true,live_price_claim:false,signal_authority:false,alert_mutation:false,order_mutation:false,financial_posting:false,status:'synthetic_test_only',analysis_allowed:true,source_docs:['native_ohlcv','session_calendar','adjustment_basis'].map((kind,i)=>({kind,sha:String(i+1).repeat(64),source_url:'https://example.invalid'}))};};
    return json([mk('TEST'),mk('OTHER')]);
  }
  if(name==='read_my_recovered_provider_native_observations')return json(id===u?[{observation_id:'synthetic-provider',source_type:'local_brokerage',status:'source_native_dated_observation',financial_posting:false,complete_roi_available:false,as_of:'2026-12-29T12:00:00Z',time_basis:'provider_fetch',source_total:'1000.00',source_market_value:'900.00',source_cash:'100.00',source_reported_cost_value:'1200.00',position_count:1,positions:[{source_key:'1234',label:'Synthetic Saudi Equity',native_currency:'SAR',source_quantity:'20',source_reported_displayed_average_cost:'60',source_price:'45',source_market_value:'900',source_reported_cost_value:'1200',source_reported_unrealized:'-300',book_quantity:'20',quantity_difference:'0'}]}]:[]);
  if(name==='read_my_finova_decision_sources'){const now=new Date().toISOString(),asOf=new Date(Date.now()-86400000).toISOString();return json(id===u?[{id:'synthetic-position',state:'historical_only_quote_stale_or_closed',fresh_until:asOf,server_at:now,financial_posting:false,alert_activation:false,aggregate_roi_authority:false,manifest:{symbol:'TEST',security_id:'synthetic-equity',currency:'USD',basis_policy:'gross_native_wac_fifo',position:{quantity:'10',average:'20',as_of:asOf},quote:{price:'10',currency:'USD',provider:'synthetic-market',source_at:asOf,observed_at:asOf,kind:'independently_verified_market_quote',session:'closed',is_open:false},complete_lots:false,lots:null,quantity_step:'1',fundamentals:{status:'missing'},concentration:null,fx:null,fee_reference:null}}]:[]);}
  if(name==='read_my_cross_refund_hold')return json({held:false,categories:[]}); // synthetic fixture has no cross-scope refund
  if(name==='read_source_native_recovery')return json({message:'Independent cash source unavailable in this synthetic budget fixture'},403);
  if(name==='read_my_budget_reallocation_scope'||name==='read_my_budget_reallocation_audit'){scopeReads++;return json(await one('select public.'+name+'()'));}
  if(name==='preview_my_budget_reallocation'){previewCalls++;return json(await one('select public.preview_my_budget_reallocation($1,$2,$3)',[v.p_from,v.p_to,v.p_minor]));}
  if(name==='apply_my_budget_reallocation'){applyCalls++;return json(await one('select public.apply_my_budget_reallocation($1,$2,$3,$4,$5,$6)',[v.p_id,v.p_from,v.p_to,v.p_minor,v.p_digest,v.p_confirm]));}
  return json([]);
 }
 if(path==='/rest/v1/investment_journal_entries'&&process.env.FINOVA_PHASE1B_RESEARCH_TEST==='1'){
   if(req.method()==='POST'){const v=req.postDataJSON();await q("insert into investment_journal_entries(id,user_id,symbol,entry_type,body,tags) values($1,$2,$3,$4,$5,$6)",[v.id,v.user_id,v.symbol,v.entry_type,v.body,v.tags]);researchWrites++;return json(null,201);}
   if(req.method()!=='GET')return json({message:'Research journal fixture only'},403);
   let rows=(await q("select * from investment_journal_entries order by created_at desc")).rows;
   const idFilter=url.searchParams.get('id');if(idFilter?.startsWith('eq.'))rows=rows.filter(x=>x.id===idFilter.slice(3));
   const symbolFilter=url.searchParams.get('symbol');if(symbolFilter?.startsWith('eq.'))rows=rows.filter(x=>x.symbol===symbolFilter.slice(3));
   return json(req.headers().accept?.includes('application/vnd.pgrst.object')?(rows[0]??null):rows);
 }
 if(path==='/rest/v1/investment_portfolios'&&req.method()==='GET')return json(id===u?[{id:portfolioId,user_id:u,name:'Synthetic brokerage',account_id:account,currency:'USD',owner:'',holdings:[{id:holdingId,user_id:u,portfolio_id:portfolioId,symbol:'TEST',name:'Synthetic Equity',quantity:10,avg_cost:20,current_value:999,asset_class:'Stock',holding_type:'ticker',realized_pnl:0,zakah_class:'Zakatable'}]}]:[]);
 if(path==='/rest/v1/investment_transactions'&&req.method()==='GET')return json(id===u?[{id:tradeId,user_id:u,account_id:account,portfolio_id:portfolioId,symbol:'TEST',type:'buy',date:'2026-12-20',quantity:10,price:20,total:200,currency:'USD',fees:1},{id:unlinkedTradeId,user_id:u,account_id:account,portfolio_id:null,symbol:'TEST',type:'sell',date:'2026-12-21',quantity:1,price:21,total:21,currency:'USD'}]:[]);
 if(path==='/rest/v1/net_worth_snapshots'&&req.method()==='GET')return json(id===u?[{user_id:u,snapshot_day:'2026-12-25',captured_at:'2026-12-25T12:00:00Z',net_worth:'100.00',buckets:{_schema:2,investments:'50.00'}},{user_id:u,snapshot_day:'2026-12-29',captured_at:'2026-12-29T12:00:00Z',net_worth:'120.00',buckets:{_schema:2,investments:'60.00'}}]:[]);
 if(path==='/rest/v1/net_worth_snapshot_revisions'&&req.method()==='GET')return json(id===u?[{user_id:u,snapshot_day:'2026-12-29',captured_at:'2026-12-29T18:00:00Z',net_worth:'125.00',buckets:{_schema:2,investments:'65.00'},revision:1}]:[]);
 if(path==='/rest/v1/installments'){await reset();const list=(await q('select i.*,jsonb_build_object(\'currency\',p.currency,\'metadata\',p.metadata,\'user_id\',p.user_id) installment_plans from installments i join installment_plans p on p.id=i.plan_id where p.user_id=$1',[id])).rows;return json(list);}
 if(path.startsWith('/rest/v1/')){if(!['GET','HEAD'].includes(req.method())){writes++;return json({message:'Read-only financial fixture'},403);}const tbl=path.split('/').at(-1);if(![...tables,'users'].includes(tbl))return json([]);let rows=(await q('select * from public."'+tbl+'"')).rows;const filter=url.searchParams.get('id');if(filter?.startsWith('eq.'))rows=rows.filter(r=>r.id===filter.slice(3));const approved=url.searchParams.get('approved');if(approved?.startsWith('eq.'))rows=rows.filter(r=>String(r.approved)===approved.slice(3));if(req.method()==='HEAD')return route.fulfill({status:200,headers:{'content-range':rows.length?'0-'+(rows.length-1)+'/'+rows.length:'*/0'},body:''});return json(req.headers().accept?.includes('application/vnd.pgrst.object')?rows[0]??null:rows);}
 return json({},403);
 }catch(e){return json({message:e.message,code:'P0001'},403);}});queue=job.catch(()=>{});return job;
});
await page.goto(base+'/#Investments',{waitUntil:'domcontentloaded'});await page.locator('input[type=email]').fill('local-budget@localhost.invalid',{timeout:60000});await page.locator('input[type=password]').fill('local-only');await page.getByRole('button',{name:'Log In',exact:true}).click();
const panel=page.getByRole('region',{name:'Budget overspend and reallocation policy',exact:true});
try{
 const recorded=page.getByRole('region',{name:'Recorded holdings workspace',exact:true});
 const archive=page.getByRole('region',{name:'Recorded wealth history',exact:true});
 await page.getByRole('navigation',{name:'Investment sections'}).waitFor({timeout:60000});
 if(mode==='owner'){
  await page.getByRole('navigation',{name:'Investment sections'}).getByRole('button',{name:'Portfolios',exact:true}).click();
  await recorded.getByRole('button',{name:'Open recorded holding TEST in Synthetic brokerage'}).click({timeout:60000});
  const modal=page.getByRole('dialog',{name:'TEST · Recorded position'});
  await modal.getByText('Recorded book details, not verified source market data').waitFor();
  if(process.env.FINOVA_PHASE1B_RESEARCH_TEST==='1'){
   const research=modal.getByRole('region',{name:'Stock Research Intelligence',exact:true});
   if(process.env.FINOVA_PHASE1B_DIAG==='1'){
    const b=research.getByRole('button',{name:'Load dated financial metrics'});console.log('RESEARCH GEOMETRY',await b.evaluate(el=>{let out=[];for(let p=el;p&&out.length<14;p=p.parentElement){const r=p.getBoundingClientRect(),s=getComputedStyle(p);out.push({tag:p.tagName,cls:p.className,x:r.x,y:r.y,w:r.width,h:r.height,scrollHeight:p.scrollHeight,clientHeight:p.clientHeight,scrollTop:p.scrollTop,overflow:s.overflow,position:s.position,transform:s.transform});}return {viewport:[innerWidth,innerHeight],out};}));await page.screenshot({path:'/tmp/phase1b-dialog-diagnostic.png'});
    await b.scrollIntoViewIfNeeded();console.log('POST SCROLL',await b.boundingBox());
   }
   await research.getByRole('button',{name:'Load dated financial metrics'}).click();
   await research.getByText('2/10 observations · 1 missing years between observed endpoints.').waitFor();
   assert.equal(await research.getByText('2025-03-31',{exact:true}).count(),0);
   if(process.env.FINOVA_PHASE1B_SEC_TEST==='1'){
    await research.getByText('Official SEC annual filing fallback (US-listed issuers)',{exact:true}).click();
    const mapping=JSON.stringify({'0':{cik_str:123,ticker:'TEST',title:'Synthetic issuer'}});
    const facts=JSON.stringify({cik:123,entityName:'Synthetic issuer',facts:{'us-gaap':{Revenues:{units:{USD:[{start:'2024-01-01',end:'2024-12-31',val:100,form:'10-K',fp:'FY',filed:'2025-02-10',accn:'0000000123-25-000001'}]}}}}});
    await research.getByLabel('Select original SEC ticker mapping JSON',{exact:true}).setInputFiles({name:'synthetic-mapping.json',mimeType:'application/json',buffer:Buffer.from(mapping)});
    await research.getByText('Synthetic issuer · matched CIK 0000000123',{exact:true}).waitFor();
    await research.getByLabel('Select original companyfacts JSON',{exact:true}).setInputFiles({name:'synthetic-facts.json',mimeType:'application/json',buffer:Buffer.from(facts)});
    await research.getByText('1/10 observed annual periods. Revenues · imported source.',{exact:true}).waitFor();
    await research.getByRole('link',{name:'10-K',exact:true}).waitFor();
    assert.equal(await research.getByRole('link',{name:'10-K',exact:true}).getAttribute('href'),'https://www.sec.gov/Archives/edgar/data/123/000000012325000001/');
   }

   await research.getByRole('button',{name:'Fair value',exact:true}).click();
   await research.getByLabel('Observed price per share (USD)',{exact:true}).fill('80');
   await research.getByLabel('Quote date',{exact:true}).fill('2026-12-25');
   await research.getByLabel('Quote source reference',{exact:true}).fill('Synthetic quote only');
   await research.getByLabel('Financial basis date',{exact:true}).fill('2026-12-01');
   await research.getByLabel('Financial filing / basis source',{exact:true}).fill('Synthetic annual filing only');
   for(const [label,base] of [['Bear','8'],['Base','10'],['Bull','12']]){
    await research.getByLabel(label+' Equity FCF per share',{exact:true}).fill(base);
    await research.getByLabel(label+' Annual growth %',{exact:true}).fill('0');
    await research.getByLabel(label+' Discount rate %',{exact:true}).fill('10');
    await research.getByLabel(label+' Terminal growth %',{exact:true}).fill('0');
   }
   await research.getByRole('button',{name:'Calculate three valuation scenarios'}).click();
   const results=research.getByRole('region',{name:'Fair value scenario results'});
   await results.getByText('100.0000',{exact:true}).waitFor();
   await results.getByText('20.00%',{exact:true}).waitFor();
   await results.getByText('25.00%',{exact:true}).waitFor();
   assert.ok(await research.evaluate(el=>el.scrollWidth<=el.clientWidth+2));
   assert.ok(await results.evaluate(el=>el.scrollWidth<=el.clientWidth+2&&[...el.children].every(x=>x.scrollWidth<=x.clientWidth+2)));
   await results.scrollIntoViewIfNeeded();await page.screenshot({path:'/tmp/finova-phase1b-fair-value-'+width+'.png'});
   await research.getByRole('button',{name:'Risk',exact:true}).click();
   const risk=research.getByRole('region',{name:'Holding risk and house goal simulation'});
   for(const [label,value] of [['Assumed current mark (USD)','10'],['Added whole shares (0 to compare hold)','2'],['Assumed entry price (USD)','10'],['Estimated total fee (USD)','1'],['Stress price decline (%)','25'],['Other equities mark (same cutoff USD, optional)','300'],['Scenario cash available including protected buffer (SAR, optional)','1000'],['Protected house savings buffer (SAR, optional)','950'],['Scenario observation date','2026-12-25'],['Dated evidence / scenario source reference','Synthetic evidence'],['Same-date USD/SAR conversion (optional)','3.75'],['FX source observation date','2026-12-25']])await risk.getByLabel(label,{exact:true}).fill(value);
   await risk.getByRole('button',{name:'Compare holding and proposed exposure'}).click();
   await risk.getByText(/25.00% → 28.57%/).waitFor();await risk.getByText(/encroaches on protected buffer by 28.7500 SAR/).waitFor();
   await risk.getByText(/encroaches on protected buffer by 28.7500 SAR/).scrollIntoViewIfNeeded();await page.screenshot({path:'/tmp/finova-phase1b-risk-'+width+'.png'});
   await research.getByRole('button',{name:'Thesis',exact:true}).click();
   const thesis=research.getByRole('region',{name:'Research thesis tracker'});
   await thesis.getByRole('button',{name:'Read previous source-dated reviews'}).click();
   await thesis.getByText(/recorded reviews/).waitFor();
   for(const [label,value] of [['Report publication date','2026-12-20'],['Filing / earnings source reference','Synthetic filing'],['Core investment thesis','Synthetic thesis'],['Key risks / what changed','Synthetic risks'],['Specific thesis invalidation condition','Synthetic condition'],['Comparable metric (optional)','Margin'],['Prior observation date','2026-09-20'],['Prior metric value','10.25'],['Current metric value','9.15'],['Comparable metric unit','percentage points']])await thesis.getByLabel(label,{exact:true}).fill(value);
   await thesis.getByLabel('Owner assessment',{exact:true}).selectOption('weakened');
   await thesis.getByText('Observed comparable metric change: -1.1 percentage points',{exact:true}).waitFor();
   await thesis.getByRole('button',{name:'Save source-dated thesis review'}).click();
   await thesis.getByText(/saved and read back from your journal/).waitFor();
   await thesis.getByRole('button',{name:'Save source-dated thesis review'}).click();
   await thesis.getByText(/saved and read back from your journal/).waitFor();
   await research.getByRole('button',{name:'Technical',exact:true}).click();
   await research.getByText(/No independently reviewed market OHLCV source available for this scope/).waitFor();
   researchTaReady=true;await research.getByRole('button',{name:'Refresh reviewed source',exact:true}).click();
   await research.getByText(/SYNTHETIC TEST FIXTURE ONLY/).waitFor();
   await research.getByRole('img',{name:/Reviewed native source candlestick and volume chart/}).waitFor();
   await research.getByText(/Rising trend observation/).waitFor();
   await research.getByRole('heading',{name:'Combined technical observations'}).waitFor();
   assert.equal(await research.getByText(/OTHER · XNYS/).count(),0);
   assert.equal(await research.getByRole('button',{name:'Accept independently reviewed OHLCV source'}).count(),0);

   console.log('PASS Phase1B research preliminary scenario and data-boundary',mode,width);
  }
  const history=modal.getByRole('region',{name:'Explicitly linked recorded executions'});
  await history.getByText('1 unlinked and 0 ambiguous rows excluded.',{exact:false}).waitFor();
  await history.getByText('Recorded total 200 USD',{exact:false}).waitFor();
  assert.equal(await history.getByText('2026-12-21',{exact:true}).count(),0);
  const target=modal.getByRole('region',{name:'Target Average Calculator',exact:true});
  await target.getByLabel('Proposed buy price (USD)').fill('10');
  await target.getByLabel('Target fee-inclusive average (USD)').fill('15');
  await target.getByLabel('Whole order fee (USD)').fill('0.01');
  await target.getByText('Minimum whole shares: 11',{exact:true}).waitFor();
  const recovery=modal.getByRole('region',{name:'Recovery and exit scenario',exact:true});
  await recovery.getByLabel('Hypothetical exit quantity').fill('3');
  await recovery.getByLabel('Estimated total exit fee').fill('0.01');
  await recovery.getByLabel('Desired minimum net profit (%)').fill('20');
  await recovery.getByText('24.01000000 USD',{exact:true}).waitFor();
  assert.equal(await modal.getByText('999 USD',{exact:false}).count(),0);
  await modal.screenshot({path:'/tmp/finova-phase1-holding-'+width+'.png'});
  await page.keyboard.press('Escape');
  await page.getByRole('button',{name:'Open source position 1234',exact:true}).click({timeout:30000});
  const provider=page.getByRole('dialog',{name:'1234 · Provider observation'});
  await provider.getByText('900 SAR',{exact:true}).waitFor();
  await provider.getByText('Provider observation: 2026-12-29',{exact:false}).waitFor();
  await provider.getByRole('region',{name:'Target Average Calculator',exact:true}).waitFor();
  await page.keyboard.press('Escape');
  await page.getByRole('navigation',{name:'Investment sections'}).getByRole('button',{name:'Overview',exact:true}).click();
  await archive.getByRole('button',{name:'Read / refresh recorded archive'}).click();
  await archive.getByText('25.00 SAR · +25.00%',{exact:true}).waitFor({timeout:30000});
  await archive.getByText('Full-window change not certified; observed endpoints only.',{exact:false}).waitFor();
  await archive.getByLabel('Metric',{exact:true}).selectOption('investments');
  await archive.getByText('15.00 SAR · +30.00%',{exact:true}).waitFor();
  await archive.getByRole('button',{name:'1D',exact:true}).click();
  await archive.getByText('1 observed day(s)',{exact:false}).waitFor();
  assert.equal(await archive.getByText('15.00 SAR · +30.00%',{exact:true}).count(),0);
  await archive.getByRole('button',{name:'Custom',exact:true}).click();
  await archive.getByLabel('Start date',{exact:true}).fill('2026-12-25');
  await archive.getByLabel('End date',{exact:true}).fill('2026-12-29');
  await archive.getByText('15.00 SAR · +30.00%',{exact:true}).waitFor();
  assert.ok(await archive.evaluate(el=>el.scrollWidth<=el.clientWidth+2));
  await archive.screenshot({path:'/tmp/finova-phase1-archive-'+width+'.png'});
  const nav=page.getByRole('navigation',{name:'Investment sections'});
  for(const name of ['Sukuk','Investment Plan','Recovery Plan','Watchlist','AI Rebalancer','Dividend Tracker','Execution History','Portfolios','Overview']){
    await nav.getByRole('button',{name,exact:true}).click();await page.getByRole('heading',{name:name+' · Source review required',exact:true}).waitFor();
    if(['Recovery Plan','Execution History','Portfolios'].includes(name))await recorded.waitFor();
    if(name==='Watchlist'&&process.env.FINOVA_PHASE1B_RESEARCH_TEST==='1'){
      const screen=page.getByRole('region',{name:'Research stock screener',exact:true});
      await screen.getByLabel('Public tickers').fill('TEST PEER');
      await screen.getByRole('button',{name:'Load comparable dated metrics'}).click();
      await screen.getByText(/2\/2 symbols with annual provider observations/).waitFor();
      await screen.getByLabel('Metric',{exact:true}).selectOption('testMetric');
      await screen.getByLabel('Period',{exact:true}).fill('2025-12-31');
      await screen.getByLabel('Threshold',{exact:true}).fill('7');
      await screen.getByText('I have confirmed selected metric definitions, units, underlying fiscal periods and currency are comparable.').click();
      await screen.getByRole('button',{name:'Screen stocks'}).click();
      await screen.getByText('TEST · match',{exact:true}).waitFor();await screen.getByText('PEER · non-match',{exact:true}).waitFor();
      await screen.getByText('TEST · match',{exact:true}).scrollIntoViewIfNeeded();await page.screenshot({path:'/tmp/finova-phase1b-screen-'+width+'.png'});
      await screen.getByText('Require dated Sharia source screening (unknown stays unassessed)').click();
      await screen.getByRole('button',{name:'Screen stocks'}).click();
      await screen.getByText('TEST · unassessed',{exact:true}).waitFor();
    }
  }
 }else{
  assert.equal(await recorded.count(),0);assert.equal(await archive.count(),0);if(process.env.FINOVA_PHASE1B_RESEARCH_TEST==='1')assert.equal(await page.getByRole('region',{name:'Stock Research Intelligence'}).count(),0);
 }
 console.log('PASS Phase1 holdings and archive app',mode,width);
}catch(e){console.log('BROWSER DIAG',mode,width,(await page.locator('body').innerText()).slice(0,1300));throw e;}finally{await page.close();}
}
await reset();if(process.env.FINOVA_PHASE1B_RESEARCH_TEST==='1'){assert.equal(researchWrites,1);assert.equal(await one('select count(*)::int from investment_journal_entries'),1);console.log('PASS Research journal idempotency across owner mobile/desktop; one metadata entry only');}assert.deepEqual(await fingerprint(),immutable);assert.equal(applyCalls,0);assert.equal(previewCalls,0);assert.equal(writes,0);console.log('PASS Phase1 recorded workspace read-only; no preview, reallocation or financial ledger writes',JSON.stringify({scopeReads,previewCalls,applyCalls,writes}));
}finally{await browser.close();}
}finally{await reset();await db.close();}
