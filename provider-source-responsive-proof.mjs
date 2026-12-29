// TEST ONLY. Built real app routes with owner/member local auth and actual
// PGlite reviewed source/account data. No mocked financial response or writes.
import {PGlite} from '@electric-sql/pglite';import {chromium} from 'playwright';import assert from 'node:assert/strict';import {readFileSync,writeFileSync,existsSync,statSync} from 'node:fs';import {join,extname} from 'node:path';
const [D,dbDir,dist,repo]=process.argv.slice(2);if(!D||!dbDir||!dist||!repo)throw Error('Private case, copied actual DB, common frozen dist and checkout required');
const proof=JSON.parse(readFileSync(join(D,'threshold-sql-proof.json'),'utf8')),db=new PGlite(dbDir),owner=proof.owner,member=proof.member,base='http://127.0.0.1:5413',q=(s,a=[])=>db.query(s,a).then(x=>x.rows);
const reset=()=>db.exec('reset role'),role=async uid=>{await reset();await q("select set_config('app.uid',$1,false),set_config('request.jwt.claim.sub',$1,false)",[uid]);await db.exec('set role authenticated')};
const tables=['assets','liabilities','goals','transactions','investment_portfolios','investment_transactions','budgets','watchlist','settings','zakat_payments','price_alerts','commodity_holdings','planned_trades','investment_plan','portfolio_universe','status_change_log','execution_logs','recurring_transactions','budget_requests','sukuk_positions','sukuk_payout_schedules','sukuk_payout_events','corporate_action_events','investment_cost_lots','reconciliation_adjustments','reconciliation_audit_events','reconciliation_runs','rewards_accounts','rewards_transactions','rewards_tx_links','rewards_lots','net_worth_snapshots','broker_statement_snapshots','notifications','installments','installment_plans','financial_statements','holdings','accounts','budget_shared_transactions'];
await reset();
for(const t of tables.filter(t=>t!=='budget_shared_transactions')){await db.exec('create table if not exists public."'+t+'"(id uuid,user_id uuid);alter table public."'+t+'" enable row level security;grant select on public."'+t+'" to authenticated;drop policy if exists local_browser_own on public."'+t+'";create policy local_browser_own on public."'+t+'" for select to authenticated using(user_id=auth.uid());');}
await db.exec("alter table users enable row level security;grant select on users to authenticated;drop policy if exists local_ui_user on users;create policy local_ui_user on users for select to authenticated using(id=auth.uid());grant select on budget_shared_transactions to authenticated");

const baseline=()=>q("select jsonb_build_object('accounts',(select jsonb_agg(to_jsonb(x) order by id) from accounts x),'transactions',(select jsonb_agg(to_jsonb(x) order by id) from transactions x),'goals',(select jsonb_agg(to_jsonb(x) order by id) from goals x),'budgets',(select jsonb_agg(to_jsonb(x) order by id) from budgets x),'installments',(select jsonb_agg(to_jsonb(x) order by id) from installment_plans x)) s").then(x=>x[0].s);const prior=await baseline();const beforeLots=await q('select to_jsonb(x) r from public.investment_cost_lots x order by id');const beforeHoldings=await q('select to_jsonb(x) r from public.holdings x order by id');const beforeTrades=await q('select to_jsonb(x) r from public.investment_transactions x order by id');
const mime={'js':'application/javascript','css':'text/css','html':'text/html','svg':'image/svg+xml','json':'application/json','png':'image/png','woff2':'font/woff2'};const jwt=p=>Buffer.from(JSON.stringify(p)).toString('base64url');
const browser=await chromium.launch({executablePath:'/tmp/chromium',headless:true,args:['--no-sandbox','--disable-dev-shm-usage']});
const results=[];
try{for(const [mode,uid] of [['owner',owner],['member',member]]){await role(uid);const user={id:uid,aud:'authenticated',role:'authenticated',email:'local-uat@localhost.invalid',email_confirmed_at:'2026-12-24T00:00:00Z',app_metadata:{provider:'email',providers:['email']},user_metadata:{},created_at:'2026-12-24T00:00:00Z'},exp=Math.floor(Date.now()/1000)+3600,token=jwt({alg:'HS256',typ:'JWT'})+'.'+jwt({sub:uid,aud:'authenticated',role:'authenticated',exp})+'.localtest';
for(const width of [320,390,1024,1280]){
 const page=await browser.newPage({viewport:{width,height:900}});let scopeReads=0,writes=0,blocked=0,financialReads=0,blockedOtherWrites=0;
 await page.route('**/*',async route=>{const req=route.request(),url=new URL(req.url()),path=url.pathname;if(url.origin!==base){blocked++;return route.abort()}const json=(body,status=200)=>route.fulfill({status,contentType:'application/json',body:JSON.stringify(body)});
 try{
 if(path.startsWith('/auth/v1/token'))return json({access_token:token,token_type:'bearer',expires_in:3600,expires_at:exp,refresh_token:'local-refresh',user});
 if(path==='/auth/v1/user')return json(user);
 if(path==='/rest/v1/rpc/ensure_own_user_profile')return json((await q('select * from users where id=auth.uid()'))[0]);
 if(path==='/rest/v1/rpc/get_shared_accounts_for_me')return json(await q('select * from public.get_shared_accounts_for_me()'));
 if(path==='/rest/v1/rpc/get_shared_budget_consumed_for_me'){const v=req.postDataJSON()??{};return json(await q('select * from public.get_shared_budget_consumed_for_me($1,$2,$3,$4)',[v.p_year??null,v.p_month??null,v.p_range_start??null,v.p_range_end??null]));}
 const sourceRpcs=['read_my_recovered_provider_native_observations','read_my_provider_cash_activity_reviews','read_my_provider_cash_activity_reports','read_my_provider_trade_detail_reviews','read_my_current_ca_reviews','read_my_finova_ca_source_successors','read_my_finova_ca_fraction_authorities','read_my_finova_scheduled_jobs','read_my_finova_threshold_alerts','refresh_my_finova_threshold_alerts','read_source_native_recovery','read_source_wallet_cache_audit','read_source_wallet_route_reviews','read_my_complete_source_wallet_ledger'];
 if(path.startsWith('/rest/v1/rpc/')){const name=path.split('/').at(-1);if(sourceRpcs.includes(name)){scopeReads++;return json((await q('select public.'+name+'() r'))[0].r)}return json({message:'Other test source unavailable',code:'PGRST202'},404);}
 if(path.startsWith('/rest/v1/')){if(!['GET','HEAD'].includes(req.method())){if(['/rest/v1/transactions','/rest/v1/accounts','/rest/v1/investment_transactions','/rest/v1/sukuk_positions','/rest/v1/sukuk_payout_events','/rest/v1/net_worth_snapshots'].includes(path)){writes++;console.log('BLOCKED FINANCIAL ATTEMPT',req.method(),path,page.url());}else blockedOtherWrites++;return json({message:'Read-only isolated UAT'},403);}
 const table=path.split('/').at(-1);if(![...tables,'users'].includes(table))return json({message:'Outside private scoped UAT',code:'42P01'},404);
 let rows=await q('select * from public."'+table+'"');const id=url.searchParams.get('id');if(id?.startsWith('eq.'))rows=rows.filter(x=>x.id===id.slice(3));const approved=url.searchParams.get('approved');if(approved?.startsWith('eq.'))rows=rows.filter(x=>String(x.approved)===approved.slice(3));if(['accounts','transactions','investment_transactions','sukuk_positions'].includes(table))financialReads++;
 if(req.method()==='HEAD')return route.fulfill({status:200,headers:{'content-range':rows.length?'0-'+(rows.length-1)+'/'+rows.length:'*/0'},body:''});if(req.headers()['accept']?.includes('application/vnd.pgrst.object'))return json(rows[0]??null);return json(rows);}
 if(path.startsWith('/functions/v1/'))return json({message:'External functions disabled'},403);
 const f0=join(dist,decodeURIComponent(path)),f=existsSync(f0)&&statSync(f0).isFile()?f0:join(dist,'index.html');return route.fulfill({status:200,contentType:mime[extname(f).slice(1)]||'application/octet-stream',body:readFileSync(f)});
 }catch(e){return json({message:e.message,code:'P0001'},403)}
 });
 const goto=async route=>page.goto(base+'/#'+encodeURIComponent(route),{waitUntil:'domcontentloaded'});
 await goto('Investments');await page.locator('input[type=email]').fill('local-uat@localhost.invalid',{timeout:90000});await page.locator('input[type=password]').fill('local-uat-only');await page.getByRole('button',{name:'Log In',exact:true}).click();
 const api=async name=>page.evaluate(async({base,token,name})=>{const r=await fetch(base+'/rest/v1/rpc/'+name,{method:'POST',headers:{Authorization:'Bearer '+token,'Content-Type':'application/json'},body:'{}'});return {status:r.status,body:await r.json()}},{base,token,name});


await page.getByRole('main',{name:'Main content'}).waitFor({timeout:90000});
const labels=['Native provider source observations','Provider monthly cash source review','Source-exclusive provider annual cash report','Reviewed provider order and distribution detail sources'];
const report={mode,width,panels:[]};
if(mode==='owner'){
 for(const name of labels){
  const region=page.getByRole('region',{name,exact:true});await region.waitFor({timeout:20000});const ds=region.locator('details:not([open]) > summary');let expanded=0;
  while(await ds.count()){await ds.first().click();expanded++;if(expanded>100)throw Error('detail expansion repeated');}
  const dim=await region.evaluate(el=>{
    const r=el.getBoundingClientRect(),visible=e=>!!e.getClientRects().length&&getComputedStyle(e).visibility!=='hidden'&&(!e.closest('details:not([open])')||!!e.closest('summary'));
    const bad=[...el.querySelectorAll('article,section,p,summary')].filter(visible).map(e=>({rect:e.getBoundingClientRect(),scroll:e.scrollWidth,client:e.clientWidth,text:(e.innerText||'').slice(0,70)})).filter(x=>x.rect.width&&(x.rect.left<0||x.rect.right>innerWidth+1||x.scroll>x.client+2)).map(x=>({right:Math.round(x.rect.right),client:x.client,scroll:x.scroll,text:x.text}));
    return {left:r.left,right:r.right,scroll:el.scrollWidth,client:el.clientWidth,articles:el.querySelectorAll('article').length,paragraphs:el.querySelectorAll('p').length,bad};
  });
  assert.ok(dim.paragraphs>0);report.panels.push({name,expanded,...dim});
 }
 const detail=page.getByRole('region',{name:labels[3],exact:true});await detail.getByText(/Executed displayed quantity/).first().waitFor();
 const native=page.getByRole('region',{name:labels[0],exact:true});await native.getByText(/Reconciled current source/).first().waitFor();
 await page.evaluate(()=>localStorage.setItem('finova_mask_sensitive_v1','1'));await page.reload({waitUntil:'domcontentloaded'});await page.getByRole('region',{name:labels[0],exact:true}).getByText(/Source total value ••••/).first().waitFor();
 report.masked=true;
}else{
 for(const name of labels)assert.equal(await page.getByRole('region',{name,exact:true}).count(),0);
 for(const name of ['read_my_recovered_provider_native_observations','read_my_provider_cash_activity_reviews','read_my_provider_cash_activity_reports','read_my_provider_trade_detail_reviews']){const rr=await api(name);assert.ok(rr.status===403||rr.status===200&&Array.isArray(rr.body)&&rr.body.length===0);}
 report.restricted=true;
}
assert.equal(writes,0);assert.equal(blockedOtherWrites,0);results.push(report);console.log(JSON.stringify(report));await page.close();
}}await reset();assert.deepEqual(await baseline(),prior);assert.deepEqual(await q('select to_jsonb(x) r from public.investment_cost_lots x order by id'),beforeLots);assert.deepEqual(await q('select to_jsonb(x) r from public.holdings x order by id'),beforeHoldings);assert.deepEqual(await q('select to_jsonb(x) r from public.investment_transactions x order by id'),beforeTrades);writeFileSync(join(D,'provider-responsive-proof.json'),JSON.stringify({results,financialSnapshotsUnchanged:true,syntheticOnly:true},null,2));
}finally{await browser.close();await db.close()}
