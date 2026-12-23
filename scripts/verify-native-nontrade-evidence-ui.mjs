import {PGlite} from '@electric-sql/pglite';import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {chromium} from '@playwright/test';import {createServer} from 'vite';import react from '@vitejs/plugin-react';
const SQL=readFileSync('supabase/migrations/20261223161204_verified_native_nontrade_evidence.sql','utf8');
const db=new PGlite(); const u='11111111-1111-4111-8111-111111111111',v='22222222-2222-4222-8222-222222222222',a='33333333-3333-4333-8333-333333333333',p='44444444-4444-4444-8444-444444444444',anchor='55555555-5555-4555-8555-555555555555',op='66666666-6666-4666-8666-666666666666',op2='77777777-7777-4777-8777-777777777777';
await db.exec(`
create role anon;create role authenticated;create role service_role;
create schema auth;create table auth.users(id uuid primary key);
create function auth.uid() returns uuid language sql as $$select nullif(current_setting('app.uid',true),'')::uuid$$;
grant usage on schema auth to authenticated,anon,service_role;grant execute on function auth.uid() to authenticated,anon,service_role;
insert into auth.users values('${u}'),('${v}');
create table public.users(id uuid primary key,role text,approved bool,signup_rejected bool);
insert into public.users values('${u}','Admin',true,false),('${v}','Restricted',true,false);
create table public.accounts(id uuid primary key,user_id uuid,type text,currency text,balance numeric,owner text);
insert into public.accounts values('${a}','${u}','Investment','SAR',500.25,null);
create table public.investment_portfolios(id uuid primary key,user_id uuid,account_id uuid,currency text,owner text);
insert into public.investment_portfolios values('${p}','${u}','${a}','USD',null);
create table public.reconciliation_adjustments(id uuid primary key,user_id uuid,entity_type text,entity_id uuid,effective_date date,mechanism text,status text,reversed_by_adjustment_id uuid,actual_value numeric);
insert into public.reconciliation_adjustments values('${anchor}','${u}','account','${a}',timezone('Asia/Riyadh',now())::date,'reconcile_balance','noop',null,500.25);
create table public.period_locks(user_id uuid,year_month text);
create table public.investment_transactions(id uuid primary key,user_id uuid,account_id uuid,portfolio_id uuid,symbol text,type text,date text,total numeric,currency text,quantity numeric,price numeric,updated_at timestamptz);
create table public.transactions(id uuid primary key,user_id uuid,amount numeric);
create table public.broker_statement_snapshots(id uuid primary key,user_id uuid,portfolio_id uuid,capital numeric,market_value numeric);
create table public.verified_trade_history_repairs(id uuid primary key,user_id uuid,portfolio_id uuid);
insert into public.broker_statement_snapshots values(gen_random_uuid(),'${u}','${p}',1000,800.125);
create table public.holdings(id uuid primary key,user_id uuid,portfolio_id uuid,quantity numeric);
create table public.investment_cost_lots(id uuid primary key,user_id uuid,portfolio_id uuid,quantity numeric);
create function public.verified_bundle_capital(p_account uuid,p_currency text) returns numeric language sql stable as $$select coalesce(sum(case when type='deposit' then total when type='withdrawal' then -total else 0 end),0) from public.investment_transactions where account_id=p_account and currency=p_currency$$;
`);
const fixtureId=i=>'80000000-0000-4000-8000-'+String(i).padStart(12,'0');const uid=()=>crypto.randomUUID();const ver='2025-01-01T00:00:00Z', events=[];
async function addRow({kind='dividend_receipt',symbol='SYN',type='dividend',date='2025-01-01',sourceDate=date,total='10',currency='SAR',qty='0',price='0',source='10',i,fee='0',vat='0',gross='0',net='0'}){
 const id=fixtureId(i),hash=i.toString(16).padStart(64,'a').slice(-64);
 await db.query('insert into public.investment_transactions values($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12)',[id,u,a,p,symbol,type,date,total,currency,qty,price,ver]);
 const base={kind,legacy_transaction_id:id,source_hash:hash,symbol,source_date:sourceDate,expected_date:date,expected_total:total,expected_currency:currency,expected_type:type,expected_updated_at:ver};
 if(kind==='dividend_receipt')events.push({...base,source_basis:'native_statement_receipt_not_gross_entitlement',source_receipt_sar:source});
 else events.push({...base,source_basis:'explicit_separate_fee_vat_statement_lines',trade_cash_basis:'gross_excludes_separate_fee_vat',trade_source_hash:i.toString(16).padStart(64,'b').slice(-64),source_quantity:qty,source_price_sar:price,source_gross_sar:gross,source_reported_trade_cash_sar:gross,source_fee_sar:fee,source_vat_sar:vat,source_net_signed_sar:net});
}
for(let i=1;i<=28;i++)await addRow({i,currency:i%2===0?'USD':'SAR',total:'10',source:i%2===0?'37.5':'10'});
await addRow({i:29,currency:'USD',total:'1',source:'3.75125',sourceDate:'2025-01-02'});
await addRow({i:30,currency:'USD',total:'2',source:'7.50125'});
await addRow({i:31,kind:'trade_fee_vat',type:'buy',qty:'2',price:'50',gross:'100',total:'100',fee:'0.12345',vat:'0.00678',net:'-100.13023'});
await addRow({i:32,kind:'trade_fee_vat',type:'buy',qty:'1',price:'20',gross:'20',total:'20',fee:'0.00123',vat:'0.00045',net:'-20.00168'});
await addRow({i:33,kind:'trade_fee_vat',type:'sell',qty:'3',price:'60',gross:'180',total:'180',fee:'0.98765',vat:'0.12345',net:'178.88890'});
await db.query('insert into public.investment_transactions values($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12)',[fixtureId(34),u,a,p,'CASH','deposit','2025-01-01','1000','SAR','0','0',ver]);
await db.exec(SQL);
await db.exec(readFileSync("supabase/migrations/20261223170605_verified_native_dividend_basis_resolution.sql","utf8"));
const plan={id:op,account_id:a,portfolio_id:p,anchor_id:anchor,expected_cash:'500.25',source_start:'2025-01-01',source_end:'2025-12-31',source_statement_close:'500.12345',scope_kind:'explicit_reviewed_nontrade_event_window_not_statement_header',native_currency:'SAR',reference_fx:'3.75',manifest_hash:'c'.repeat(64),events};
await db.exec(`set role authenticated;select set_config('app.uid','${u}',false)`);
const rpc=async(name,args)=>{const params=args.map((_,i)=>'$'+(i+1)).join(',');return Object.values((await db.query('select public.'+name+'('+params+') as r',args)).rows[0])[0];};
const preview=async p=>rpc('preview_verified_native_nontrade',[JSON.stringify(p)]);const scoped=async p=>rpc('preview_verified_native_nontrade_scope',[JSON.stringify(p)]);
const commit=async p=>rpc('commit_verified_native_nontrade',[JSON.stringify(p)]);
const read=async()=>rpc('read_verified_native_nontrade',[a,p]);
let browser,server,previewCalls=0,readCalls=0,otherCalls=0,commits=0,revPreviews=0,revokes=0,nativeReadEnabled=false;
const snap=async()=>{await db.exec('reset role');try{return JSON.stringify((await db.query("select (select jsonb_agg(to_jsonb(x) order by id) from accounts x) accounts,(select jsonb_agg(to_jsonb(x) order by id) from investment_transactions x) ledger,(select jsonb_agg(to_jsonb(x) order by id) from holdings x) holdings,(select jsonb_agg(to_jsonb(x) order by id) from investment_cost_lots x) lots")).rows[0]);}finally{await db.exec('set role authenticated');}};
const original=await snap();
const value=async q=>{await db.exec('reset role');try{return Object.values((await db.query(q)).rows[0])[0];}finally{await db.exec('set role authenticated');}};
process.env.VITE_SUPABASE_URL='http://127.0.0.1:54321';process.env.VITE_SUPABASE_ANON_KEY='synthetic-key-no-production';
try{
 server=await createServer({configFile:false,plugins:[react()],server:{host:'127.0.0.1',port:5197,strictPort:true}});await server.listen();
 browser=await chromium.launch({executablePath:process.env.FINOVA_TEST_CHROMIUM||undefined,headless:true,args:['--no-sandbox']});
 const page=await browser.newPage({viewport:{width:375,height:812}});
 await page.route('http://127.0.0.1:54321/**',async route=>{
   const req=route.request(),url=new URL(req.url()),headers={'access-control-allow-origin':'*','access-control-allow-headers':'*','access-control-allow-methods':'GET,POST,OPTIONS','content-type':'application/json'};
   if(req.method()==='OPTIONS')return route.fulfill({status:204,headers});
   try{const payload=req.postDataJSON();let result;
    if(url.pathname.endsWith('/rpc/preview_verified_native_nontrade_scope')){previewCalls++;result=await scoped(payload.p);}
    else if(url.pathname.endsWith('/rpc/read_exact_split_trade_settlement_scope')){assert.equal(payload.p_portfolio,p);result={accountId:a,portfolioId:p,sourceAuthority:'immutable_split_adjusted_raw_source',completeAccountCash:false,netRealized:'unavailable',facts:[]};}
    else if(url.pathname.endsWith('/rpc/read_native_capital_membership')){assert.equal(payload.p_account,a);result={accountId:a,groups:[],not_closing_balance:true,ledger_mutated:false};}
    else if(url.pathname.endsWith('/rpc/read_native_capital_alias')){assert.equal(payload.p_account,a);result={accountId:a,groups:[],not_closing_balance:true,ledger_mutated:false};}
    else if(url.pathname.endsWith('/rpc/read_native_dividend_source_basis')){result=await rpc('read_native_dividend_source_basis',[payload.p_account,payload.p_portfolio]);}
    else if(url.pathname.endsWith('/rpc/preview_native_dividend_source_basis')){result=await rpc('preview_native_dividend_source_basis',[JSON.stringify(payload.p)]);}
    else if(url.pathname.endsWith('/rpc/accept_native_dividend_source_basis')){result=await rpc('accept_native_dividend_source_basis',[JSON.stringify(payload.p)]);}
    else if(url.pathname.endsWith('/rpc/reverse_native_dividend_source_basis')){result=await rpc('reverse_native_dividend_source_basis',[payload.p_id,payload.p_anchor,payload.p_expected_cash,payload.p_reason]);}
    else if(url.pathname.endsWith('/rpc/read_verified_native_nontrade')){readCalls++;assert.equal(payload.p_account,a);assert.equal(payload.p_portfolio,p);result=await read();}
    else if(url.pathname.endsWith('/rpc/commit_verified_native_nontrade')){commits++;assert.equal(payload.p.id,plan.id);assert.deepEqual(payload.p.events,plan.events);result=await commit(payload.p);}
    else if(url.pathname.endsWith('/rpc/read_exact_equivalent_group_settlement_scope')){assert.equal(payload.p_portfolio,p);result={accountId:a,portfolioId:p,nativeCurrency:'SAR',isAccountClosingBalance:false,groups:[]};}
    else if(url.pathname.endsWith('/rpc/read_exact_native_sar_settlement_scope')){assert.equal(payload.p_portfolio,p);result={accountId:a,portfolioId:p,nativeCurrency:'SAR',isAccountClosingBalance:false,facts:nativeReadEnabled?events.filter(e=>e.kind==='trade_fee_vat').map((e,i)=>({sourceId:'synthetic-native-'+i,legacyId:e.legacy_transaction_id,sourceHash:e.trade_source_hash,accountId:a,portfolioId:p,symbol:e.symbol,date:e.source_date,type:e.expected_type,quantity:e.source_quantity,cashAmount:e.source_reported_trade_cash_sar,cashCurrency:'SAR',grossPriceBasisSar:e.source_gross_sar,authority:'immutable_native_sar_source'})):[]};}
    else if(url.pathname.endsWith('/rpc/read_exact_execution_evidence_scope')){assert.equal(payload.p_portfolio,p);result={portfolioId:p,referenceFxSarPerUsd:'3.75',referenceFxKind:'finova_reference_not_execution_fx',symbols:[]};}
    else if(url.pathname.endsWith('/rpc/preview_revoke_verified_native_nontrade')){revPreviews++;result=await rpc('preview_revoke_verified_native_nontrade',[payload.p_batch,payload.p_manifest_hash,payload.p_anchor,payload.p_expected_cash,payload.p_reason]);}
    else if(url.pathname.endsWith('/rpc/revoke_verified_native_nontrade')){revokes++;result=await rpc('revoke_verified_native_nontrade',[payload.p_batch,payload.p_manifest_hash,payload.p_anchor,payload.p_expected_cash,payload.p_reason]);}
    else{otherCalls++;throw Error('Unexpected network RPC');}
    await route.fulfill({status:200,headers,body:JSON.stringify(result)});
   }catch(e){await route.fulfill({status:400,headers,body:JSON.stringify({message:String(e.message)})});}
 });
 await page.goto('http://127.0.0.1:5197/e2e/fixtures/native-nontrade-evidence.html');
 const panel=page.locator('[aria-label="Verified native statement nontrade evidence"]');
 await panel.locator('summary').first().click();await panel.locator('select').selectOption(p);
 await panel.getByRole('button',{name:'Read committed source evidence'}).click();await panel.getByText('No current verified native nontrade source facts in this scope.',{exact:true}).waitFor();
 const upload=async (p,n=0)=>panel.locator('input[type=file]').nth(n).setInputFiles({name:'reviewed.json',mimeType:'application/json',buffer:Buffer.from(JSON.stringify(p))});
 await upload({...plan,unexpectedPersonalField:'blocked'});await panel.getByText('Invalid or mismatched sanitized source-only plan.',{exact:false}).waitFor();assert.equal(previewCalls,0);
 await upload(plan);await panel.getByRole('checkbox').check();await panel.getByRole('button',{name:'Preview current scoped native evidence'}).click();
 await panel.getByText('Exact owner-scoped preview verified against current rows.',{exact:false}).waitFor();
 await panel.getByText('28 source/reference matched receipts · 2 divergent receipts needing review · 6 distinct explicit fee/VAT components.',{exact:true}).waitFor();
 await panel.getByText('Cutoff or balance definition not proven equivalent;', {exact:false}).waitFor();
 assert.equal(previewCalls,1);assert.equal(otherCalls,0);assert.equal(await snap(),original);
 assert.equal(Number(await value('select count(*) from verified_native_nontrade_batches')),0);
 const visibleAmount=String((await scoped(plan)).native_dividend_receipts_sar)+' SAR';
 assert.ok((await panel.innerText()).includes(visibleAmount));
 await page.getByRole('button',{name:'Toggle privacy'}).click();assert.ok(!(await panel.innerText()).includes(visibleAmount));await page.getByRole('button',{name:'Toggle privacy'}).click();
 await page.setViewportSize({width:390,height:844});assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth<=window.innerWidth),true);
 await page.setViewportSize({width:375,height:812});assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth<=window.innerWidth),true);
 await panel.getByRole('button',{name:'Commit verified native source evidence'}).click();await page.getByRole('button',{name:'Cancel',exact:true}).click();assert.equal(commits,0);assert.equal(await snap(),original);
 await panel.getByRole('button',{name:'Commit verified native source evidence'}).click();await page.getByRole('button',{name:'Commit reviewed native evidence',exact:true}).click();await panel.getByText('Verified native evidence committed.',{exact:false}).waitFor();
 assert.equal(commits,1);assert.equal(await snap(),original);
 await panel.getByRole('button',{name:'Read committed source evidence'}).click();await panel.getByText('28 source/reference aligned receipts · 0 accepted native source basis · 2 divergent receipts · 6 distinct explicit fee/VAT components · 0 stale/invalid source facts excluded.',{exact:true}).waitFor();
 assert.equal(await snap(),original);assert.equal(commits,1);assert.equal(otherCalls,0);
 const settlement=page.locator('#verified-historical-settlement');await settlement.locator('summary').first().click();await settlement.locator('select').selectOption(a);await settlement.getByRole('button',{name:'Read verified historical settlement'}).click();
 await settlement.getByText(/Verified source movements:|Audited historical settlement unavailable/).waitFor();
 await settlement.getByText('Verified source movements: 28; missing source evidence: 6; excluded non-economic cash basis: 0.',{exact:true}).waitFor({timeout:3000});
 await settlement.getByText('Verified native cash movement subtotal: 665.00 SAR · 0.00 USD',{exact:true}).waitFor();
 await settlement.getByText('Explicit separate cost components verified against counted gross source: 0; pending gross source proof: 6.',{exact:true}).waitFor();
 await settlement.getByText('unresolved cutoff/definition difference',{exact:false}).waitFor();assert.equal(await snap(),original);
 nativeReadEnabled=true;await settlement.getByRole('button',{name:'Read verified historical settlement'}).click();
 await settlement.getByText('Verified source movements: 31; missing source evidence: 3; excluded non-economic cash basis: 0.',{exact:true}).waitFor();
 await settlement.getByText('Verified native cash movement subtotal: 723.76 SAR · 0.00 USD',{exact:true}).waitFor();
 await settlement.getByText('Explicit separate cost components verified against counted gross source: 6; pending gross source proof: 0.',{exact:true}).waitFor();
 assert.equal(await snap(),original);

 // Explicit acceptance uses existing source facts only, no new upload or book edits.
 const basis=panel.locator('details').filter({has:page.locator('summary').filter({hasText:'Review exact divergent dividend receipt basis'})}).last();
 await basis.locator('summary').click();
 await basis.getByLabel('Divergent receipt').selectOption(events[28].source_hash);
 await basis.getByLabel('Verified same-day cash anchor ID').fill(anchor);
 await basis.getByLabel('Exact available SAR cash').fill('500.25');
 await basis.getByRole('button',{name:'Preview source receipt basis'}).click();
 await basis.getByText('Exact source-native receipt basis verified. No financial change.',{exact:true}).waitFor();
 assert.equal(await snap(),original);await basis.getByRole('button',{name:'Accept reviewed receipt basis'}).click();
 await page.getByRole('button',{name:'Cancel',exact:true}).click();assert.equal(Number(await value('select count(*) from verified_native_dividend_basis_resolutions')),0);
 await basis.getByRole('button',{name:'Accept reviewed receipt basis'}).click();await page.getByRole('button',{name:'Accept source receipt basis',exact:true}).click();
 await panel.getByText('28 source/reference aligned receipts · 1 accepted native source basis · 1 divergent receipts',{exact:false}).waitFor();assert.equal(await snap(),original);
 await settlement.getByRole('button',{name:'Read verified historical settlement'}).click();
 await settlement.getByText('Verified source movements: 32; missing source evidence: 2; excluded non-economic cash basis: 0.',{exact:true}).waitFor();
 await settlement.getByText('Reviewed native receipt basis accepted: 1; divergent source receipts excluded: 1;', {exact:false}).waitFor();
 assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth<=window.innerWidth),true);
 // Current receipt source basis stays reversible without changing the original source batch.
 await basis.locator('summary').click();await basis.getByRole('button',{name:'Read active receipt basis reviews'}).click();
 await basis.getByLabel('Verified same-day cash anchor ID').fill(anchor);await basis.getByLabel('Exact available SAR cash').fill('500.25');
 await basis.getByLabel('Separate revocation reason').fill('Synthetic reviewed basis revocation');
 await basis.getByRole('button',{name:'Revoke accepted basis'}).click();await page.getByRole('button',{name:'Revoke source basis',exact:true}).click();
 await panel.getByText('28 source/reference aligned receipts · 0 accepted native source basis · 2 divergent receipts',{exact:false}).waitFor();assert.equal(await snap(),original);
 const reversal={batch_id:plan.id,manifest_hash:plan.manifest_hash,account_id:a,portfolio_id:p,anchor_id:anchor,expected_cash:'500.25',reason:'Synthetic independently reviewed source revision'};
 await upload(reversal,1);await panel.getByRole('checkbox').check();await panel.getByRole('button',{name:'Preview reviewed native revocation'}).click();await panel.getByText('Exact active evidence revocation reviewed. Nothing changed.',{exact:true}).waitFor();
 assert.equal(revPreviews,1);assert.equal(revokes,0);assert.equal(await snap(),original);
 await panel.getByRole('button',{name:'Apply reviewed native revocation'}).click();await page.getByRole('button',{name:'Cancel',exact:true}).click();assert.equal(revokes,0);
 await panel.getByRole('button',{name:'Apply reviewed native revocation'}).click();await page.getByRole('button',{name:'Revoke exact native evidence',exact:true}).click();await panel.getByText('Reviewed native evidence revoked.',{exact:false}).waitFor();assert.equal(revokes,1);assert.equal(await snap(),original);
 await panel.getByRole('button',{name:'Read committed source evidence'}).click();await panel.getByText('No current verified native nontrade source facts in this scope.',{exact:true}).waitFor();
 // Restricted role cannot read or preview.
 await page.getByRole('button',{name:'Switch role'}).click();assert.equal(await panel.count(),0);assert.equal(readCalls,8);
 console.log('PASS synthetic authenticated mobile preview/read panel: exact 30/2/6, privacy mask, unknown plan fields blocked, explicit commit/cancel/revocation, scope and restricted role, financial invariants unchanged.');
}finally{await browser?.close();await server?.close();await db.close();}
