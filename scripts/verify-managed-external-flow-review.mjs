import {PGlite} from '@electric-sql/pglite';
import {chromium} from 'playwright';
import {readFileSync,writeFileSync,existsSync,statSync} from 'node:fs';
import {join,extname} from 'node:path';
import {createHash} from 'node:crypto';
import assert from 'node:assert/strict';
const [dir,pdfPath,dist,globalDir,arcDir]=process.argv.slice(2);
if(!dir||!pdfPath)throw Error('Original issuer source data required');
const x=JSON.parse(readFileSync(join(dir,'managed-external-source.json'),'utf8')),bank=readFileSync(pdfPath),att=readFileSync(join(dir,'owner-attestation.json')),receipt=readFileSync(join(dir,'IMG_6040.png'));
const sha=b=>createHash('sha256').update(b).digest('hex');
const sourcePortal=JSON.parse(readFileSync(join(dir,'managed-portal-actual.json'),'utf8'));
const globalSource=globalDir?JSON.parse(readFileSync(join(globalDir,'global-exceptions-actual.json'),'utf8')):null;
const arcSource=arcDir?JSON.parse(readFileSync(join(arcDir,'arc-managed-cash-manifest.json'),'utf8')):null;
assert.equal(sha(bank),x.bank.issuer_sha256);assert.equal(sha(att),x.bank.owner_evidence_sha256);assert.equal(sha(receipt),x.manifest.provider_receipt_sha);
const id=n=>'00000000-0000-4000-8000-'+String(n).padStart(12,'0'),u=id(1),member=id(2),cust=id(3),rev=id(4),a=id(5),bid=id(6),rid=id(7),db=new PGlite(),
q=(s,v=[])=>db.query(s,v).then(r=>r.rows),one=async(s,v=[])=>Object.values((await q(s,v))[0])[0],
reset=()=>db.exec('reset role'),role=async (uid,r='authenticated')=>{await reset();await q("select set_config('app.uid',$1,false)",[uid]);await db.exec('set role '+r);};
let browser;
try{
 await db.exec(`create role anon;create role authenticated;create role service_role;create role finova_source_custodian;create role finova_source_reviewer;
 create schema auth;create table auth.users(id uuid primary key);create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('app.uid',true),'')::uuid$$;grant usage on schema auth to authenticated,finova_source_custodian,finova_source_reviewer;grant execute on function auth.uid() to authenticated,finova_source_custodian,finova_source_reviewer;
 create table public.users(id uuid primary key,role text,approved bool,signup_rejected bool);create table public.accounts(id uuid primary key,user_id uuid,type text,currency text,balance numeric,name text,owner text);
 create table public.account_shares(account_id uuid,owner_user_id uuid,show_balance bool);
 create table public.transactions(id uuid primary key,user_id uuid,amount numeric,"accountId" uuid,status text,date date,category text,type text);
 create table public.investment_transactions(id uuid primary key,user_id uuid);
 create table public.investment_portfolios(id uuid primary key,user_id uuid,account_id uuid,name text,currency text,owner text);
 create table public.holdings(id uuid primary key,user_id uuid,portfolio_id uuid,symbol text,quantity numeric,avg_cost numeric,current_value numeric,updated_at timestamptz,price_updated_at timestamptz,holding_type text);
 create table public.investment_cost_lots(id uuid primary key,user_id uuid);
 create table public.reconciliation_adjustments(id uuid primary key,user_id uuid);
 create table public.period_locks(id uuid primary key,user_id uuid);
 create table public.budget_shares(id uuid primary key,user_id uuid);
 create table public.budget_shared_transactions(id uuid primary key,user_id uuid);
 create table public.rewards_tx_links(id uuid primary key,user_id uuid);
 create table public.recovered_archived_own_account_relationships(user_id uuid,account_id uuid,peer_hash text,peer_mask text);
 create function public.deny_exact_execution_evidence_mutation() returns trigger language plpgsql as $$begin raise exception 'Immutable source review';end$$;
 create function public.reject_recovered_bank_scope_mutation() returns trigger language plpgsql as $$begin raise exception 'Immutable recovered source review';end$$;
 create function public.recovered_bank_scope_snapshot(u uuid) returns jsonb language sql stable as $$select jsonb_build_array((select jsonb_agg(to_jsonb(a) order by id) from public.accounts a where a.user_id=u),(select jsonb_agg(to_jsonb(t) order by id) from public.transactions t where t.user_id=u),(select jsonb_agg(to_jsonb(h) order by id) from public.holdings h where h.user_id=u),(select jsonb_agg(to_jsonb(i) order by id) from public.investment_transactions i where i.user_id=u))$$;`);
 for(const [uid,r] of [[u,'Admin'],[member,'Restricted'],[cust,'Admin'],[rev,'Admin']]){await q('insert into auth.users values($1)',[uid]);await q('insert into public.users values($1,$2,true,false)',[uid,r]);}
 await q("insert into accounts values($1,$2,'Checking','SAR',$3,'Reviewed issuer historical cutoff','')",[a,u,Number(x.bank.closing_minor)/100]);
 const managedAccount=id(20),version='2026-12-25T00:00:00Z';
 // Unrelated synthetic, unchanged book placeholders; actual provider source screenshots drive the observed values.
 await q("insert into accounts values($1,$2,'Investment','SAR',0,'Managed source review fixture','')",[managedAccount,u]);
 const details=[],list=[],docs=[],files=[];
 for(const [j,d] of sourcePortal.details.entries()){
   const port=id(30+j),hold=id(40+j),bytes=readFileSync(join(dir,d.file));assert.equal(sha(bytes),d.document_sha);docs.push({sha:d.document_sha,role:'detail'});files.push(bytes);
   await q("insert into investment_portfolios values($1,$2,$3,$4,'USD','')",[port,u,managedAccount,d.label]);
   await q("insert into holdings values($1,$2,$3,'MANAGED_SOURCE_FIXTURE',1,0,0,$4,$4,'manual_fund')",[hold,u,port,version]);
   details.push({...d,portfolio_id:port,holding_id:hold,book_symbol:'MANAGED_SOURCE_FIXTURE',book_quantity:'1',book_version:version,book_placeholder_basis:'0',book_placeholder_value:'0'});
   list.push({portfolio_id:port,list_value:d.list_value});
 }
 const listBytes=readFileSync(join(dir,sourcePortal.list_file));docs.push({sha:sha(listBytes),role:'list'},{sha:sha(receipt),role:'transfers'},{sha:sha(bank),role:'bank_issuer'});files.push(listBytes,receipt,bank);
 const portalManifest={scope:'native_managed_provider_screenshots_no_economics',account_id:managedAccount,docs};
 const portalPayload={provider_scope:'managed_portfolios',detail_currency:'USD',list_currency:'USD',aggregate_currency:'SAR',detail_period:'since_inception',valuation_cutoff_known:false,received_at:sourcePortal.received_at,details,list,aggregate_value:sourcePortal.aggregate_value,
 transfer_pairs:x.manifest.flows.filter(f=>f.basis==='original_provider_receipt').map((f,j)=>{const br=x.bank.rows[f.ordinal-1],nativeMinor=-BigInt(f.signed_minor);return {bank_ordinal:f.ordinal,receipt_ordinal:j+1,recipient:'managed_provider_all_portfolios',bank_merchant:'AL RAJHI CAPITAL',funding_method:'Apple Pay',bank_source_kind:'Online purchase Apple pay (Domestic)',bank_date:f.date,provider_date:f.date,bank_minute_original:f.time,provider_minute_original:f.provider_minute_original,bank_running_minor:br.running_minor,date:f.date,currency:'SAR',bank_minor:f.signed_minor,receipt_amount:String(nativeMinor/100n)+'.'+String(nativeMinor%100n).padStart(2,'0'),bank_source_sha:f.source_hash};})};
 const before=await one('select recovered_bank_scope_snapshot($1)',[u]);
 await db.exec(readFileSync('supabase/test-only/recovered_native_bank_statement_ledger.sql','utf8'));
 await db.exec(readFileSync('supabase/test-only/recovered_managed_external_flow_review.sql','utf8'));
 await db.exec(readFileSync('supabase/test-only/recovered_managed_portal_observations.sql','utf8'));
 const p={...x.bank,account_id:a},m={...x.manifest,bank_review_id:bid};
 await role(cust,'finova_source_custodian');const bd=await one('select retain_recovered_native_bank_statement($1,$2,$3::jsonb,$4,$5)',[bid,u,JSON.stringify(p),bank,att]);
 await role(rev,'finova_source_reviewer');await q('select confirm_recovered_native_bank_statement($1,$2,$3,$4)',[bid,bd,bank,att]);await role(u);const native=await one('select commit_recovered_native_bank_statement($1,$2)',[bid,bd]);assert.equal(native.row_count,p.rows.length);
 await role(cust,'finova_source_custodian');
 const dup=structuredClone(m);dup.flows.push(dup.flows[0]);await assert.rejects(q('select managed_external_flow_retain($1,$2,$3::jsonb,$4,$5,$6)',[rid,u,JSON.stringify(dup),bank,att,receipt]),/Distinct/);
 const wrong=structuredClone(m);wrong.flows[0].signed_minor='-1';await assert.rejects(q('select managed_external_flow_retain($1,$2,$3::jsonb,$4,$5,$6)',[rid,u,JSON.stringify(wrong),bank,att,receipt]),/occurrence changed/);
 await assert.rejects(q('select managed_external_flow_retain($1,$2,$3::jsonb,$4,$5,$6)',[rid,u,JSON.stringify(m),bank,Buffer.from('wrong owner evidence'),receipt]),/Exact original/);
 const d=await one('select managed_external_flow_retain($1,$2,$3::jsonb,$4,$5,$6)',[rid,u,JSON.stringify(m),bank,att,receipt]);
 await assert.rejects(q('select managed_external_flow_confirm($1,$2,$3,$4,$5)',[rid,d,bank,att,receipt]),/permission denied/);
 await role(rev,'finova_source_reviewer');let report=await one('select managed_external_flow_confirm($1,$2,$3,$4,$5)',[rid,d,bank,att,receipt]);
 const sum=m.flows.filter(v=>v.direction==='deposit').reduce((n,r)=>n-BigInt(r.signed_minor),0n);
 assert.equal(report.deposit_minor,String(sum));assert.equal(report.deposit_count,m.flows.length);assert.equal(report.owner_attested_no_withdrawal_in_year,m.owner_attested_no_withdrawal_in_year===true);assert.equal(report.rows.length,m.flows.length);assert.equal(report.annual_roi,null);assert.equal(report.provider_native_withdrawal_total,null);assert.equal(report.financial_posting,false);
 await role(cust,'finova_source_custodian');
 const pd=await one('select retain_managed_portal_observation($1,$2,$3::jsonb,$4::jsonb,$5::bytea[])',[id(8),u,JSON.stringify(portalManifest),JSON.stringify(portalPayload),files]);
 await role(rev,'finova_source_reviewer');
 const current=await one('select confirm_managed_portal_observation($1,$2::jsonb,$3::jsonb,$4::bytea[],$5)',[id(8),JSON.stringify(portalManifest),JSON.stringify(portalPayload),files,pd]);
 assert.equal(current.details.length,sourcePortal.details.length);assert.equal(current.annual_roi_available,false);assert.equal(current.financial_posting,false);assert(current.bank_pairs.every(x=>x.canonical_bank_source_present===true));
 await role(u);assert.equal((await one('select read_my_managed_portal_observations()'))[0].details_total_minor,current.details_total_minor);
 assert.equal((await one('select read_my_managed_external_flows()'))[0].deposit_minor,String(sum));await role(member);await assert.rejects(q('select read_my_managed_external_flows()'),/Approved owner required/);
 await reset();assert.deepEqual(await one('select recovered_bank_scope_snapshot($1)',[u]),before);await assert.rejects(q('update recovered_managed_external_flow_reviews set manifest=\'{}\''),/Immutable/);
 console.log('PASS original issuer canonical registry, owner-confirmed distinct exact managed funding occurrences, wrong/duplicate/tamper rejected, no financial writes.');
 let exceptions=null;
 if(globalSource){
   const gdocs=globalSource.documents.map(d=>readFileSync(join(globalDir,d.name))),gatt=readFileSync(join(globalDir,'origin-attestation.json'));
   await reset();await db.exec(readFileSync('supabase/test-only/recovered_global_route_exceptions.sql','utf8'));
   await role(cust,'finova_source_custodian');
   const repeated=structuredClone(globalSource);repeated.events.push(repeated.events[0]);await assert.rejects(q('select global_route_exception_retain($1,$2,$3::jsonb,$4::bytea[],$5)',[id(9),u,JSON.stringify(repeated),gdocs,gatt]),/Repeated/);
   const fake=structuredClone(globalSource);fake.events[0].source_account_id=id(5);await assert.rejects(q('select global_route_exception_retain($1,$2,$3::jsonb,$4::bytea[],$5)',[id(9),u,JSON.stringify(fake),gdocs,gatt]),/no invented peer/);
   if(globalSource.owner_accepts_review_with_exceptions){const invalid=structuredClone(globalSource);delete invalid.exception_followup_reference;await assert.rejects(q('select global_route_exception_retain($1,$2,$3::jsonb,$4::bytea[],$5)',[id(9),u,JSON.stringify(invalid),gdocs,gatt]),/separate exception follow-up/);}
   const gd=await one('select global_route_exception_retain($1,$2,$3::jsonb,$4::bytea[],$5)',[id(9),u,JSON.stringify(globalSource),gdocs,gatt]);
   await role(rev,'finova_source_reviewer');exceptions=await one('select global_route_exception_confirm($1,$2,$3::bytea[],$4)',[id(9),gd,gdocs,gatt]);
   assert.equal(exceptions.unmatched_count,globalSource.events.length);assert.equal(exceptions.unmatched_source_minor,String(globalSource.events.reduce((n,x)=>n+BigInt(x.minor),0n)));assert.equal(exceptions.relationship_closure,false);assert.equal(exceptions.review_accepted_with_exceptions,globalSource.owner_accepts_review_with_exceptions===true);if(globalSource.owner_accepts_review_with_exceptions)assert.equal(exceptions.review_status,'closed_with_tracked_exceptions');assert(exceptions.rows.every(r=>!r.relationship_matched&&!r.source_account_id));
   await role(u);assert.equal((await one('select read_my_global_route_exceptions()'))[0].unmatched_count,globalSource.events.length);
   await role(member);await assert.rejects(q('select read_my_global_route_exceptions()'),/Approved owner required/);
   await reset();assert.deepEqual(await one('select recovered_bank_scope_snapshot($1)',[u]),before);
   console.log('PASS original provider source gap register, explicit unresolved lineage, duplicate and invented source denied, retained amounts unchanged');
 }
 let arc=null;
 if(arcSource){
   const image=readFileSync(join(arcDir,'IMG_6039.png')),owner=readFileSync(join(arcDir,'arc-managed-cash-owner.json')),connector=readFileSync(join(arcDir,'arc-current-connector-private.json'));
   await reset();await db.exec(readFileSync('supabase/test-only/recovered_broker_cash_display_review.sql','utf8'));
   await role(cust,'finova_source_custodian');
   const wrong=structuredClone(arcSource);wrong.displayed_total_minor=String(BigInt(wrong.displayed_total_minor)+1n);
   await assert.rejects(q('select broker_cash_display_retain($1,$2,$3::jsonb,$4,$5,$6)',[id(10),u,JSON.stringify(wrong),image,owner,connector]),/Displayed cash amounts/);
   const noatt=structuredClone(arcSource);noatt.managed_owner_confirmed=false;
   await assert.rejects(q('select broker_cash_display_retain($1,$2,$3::jsonb,$4,$5,$6)',[id(10),u,JSON.stringify(noatt),image,owner,connector]),/owner-confirmed/);
   const ad=await one('select broker_cash_display_retain($1,$2,$3::jsonb,$4,$5,$6)',[id(10),u,JSON.stringify(arcSource),image,owner,connector]);
   await role(rev,'finova_source_reviewer');arc=await one('select broker_cash_display_confirm($1,$2,$3,$4,$5)',[id(10),ad,image,owner,connector]);
   assert.equal(arc.managed_attributed_displayed_minor,String(BigInt(arcSource.displayed_total_minor)-BigInt(arcSource.displayed_primary_minor)-BigInt(arcSource.displayed_local_minor)-BigInt(arcSource.displayed_fund_minor)-BigInt(arcSource.displayed_crowdfunding_minor)));
   assert.equal(arc.managed_cash_non_additive_to_provider_valuation,true);assert.equal(arc.annual_roi,null);assert.equal(arc.financial_posting,false);
   await role(u);assert.equal((await one('select read_my_broker_cash_display_reviews()'))[0].managed_attributed_displayed_minor,arc.managed_attributed_displayed_minor);
   await role(member);await assert.rejects(q('select read_my_broker_cash_display_reviews()'),/Approved owner required/);
   await reset();assert.deepEqual(await one('select recovered_bank_scope_snapshot($1)',[u]),before);
   console.log('PASS actual original displayed cash, owner-confirmed managed attribution, exact local/fund holdings and native foreign cash, no additive managed cash or posting');
 }
 const results=[];
 if(dist){
 const tables=['assets','liabilities','goals','transactions','investment_portfolios','investment_transactions','budgets','watchlist','settings','zakat_payments','price_alerts','commodity_holdings','planned_trades','investment_plan','portfolio_universe','status_change_log','execution_logs','recurring_transactions','budget_requests','sukuk_positions','sukuk_payout_schedules','sukuk_payout_events','corporate_action_events','investment_cost_lots','reconciliation_adjustments','reconciliation_audit_events','reconciliation_runs','rewards_accounts','rewards_transactions','rewards_tx_links','rewards_lots','net_worth_snapshots','broker_statement_snapshots','notifications','installments','installment_plans','financial_statements','holdings','accounts','budget_shared_transactions','budget_shares','categories','permissions','period_locks','subscriptions'];
 // All unrelated financial tables are empty or synthetic, never copied from production.
 for(const t of tables){await db.exec('create table if not exists public."'+t+'"(id uuid,user_id uuid);alter table public."'+t+'" enable row level security;grant select on public."'+t+'" to authenticated;create policy local_owner_'+t+' on public."'+t+'" for select to authenticated using(user_id=auth.uid())');}
 await db.exec('alter table users enable row level security;grant select on users to authenticated;create policy own_user on users for select to authenticated using(id=auth.uid())');
 const base='http://127.0.0.1:5413',mime={mjs:'application/javascript',js:'application/javascript',css:'text/css',html:'text/html',svg:'image/svg+xml',json:'application/json',png:'image/png',woff2:'font/woff2'},jwt=p=>Buffer.from(JSON.stringify(p)).toString('base64url');
 browser=await chromium.launch({executablePath:process.env.FINOVA_TEST_CHROMIUM??'/tmp/chromium',headless:true,args:['--no-sandbox','--disable-dev-shm-usage']});let writes=0;
 for(const [mode,uid,width] of [['owner',u,390],['owner',u,1280],['member',member,390],['member',member,1280]]){
 const page=await browser.newPage({viewport:{width,height:900}});let queue=Promise.resolve();const user={id:uid,aud:'authenticated',role:'authenticated',email:'local-uat@localhost.invalid',email_confirmed_at:'2026-12-24T00:00:00Z',app_metadata:{provider:'email',providers:['email']},user_metadata:{},created_at:'2026-12-24T00:00:00Z'},exp=Math.floor(Date.now()/1000)+3600,token=jwt({alg:'HS256',typ:'JWT'})+'.'+jwt({sub:uid,aud:'authenticated',role:'authenticated',exp,aal:'aal1'})+'.localtest';
 await page.route('**/*',route=>{const req=route.request(),url=new URL(req.url()),path=url.pathname;if(url.origin!==base)return route.abort();const json=(b,status=200)=>route.fulfill({status,contentType:'application/json',body:JSON.stringify(b)});
 if(!path.startsWith('/auth/')&&!path.startsWith('/rest/')&&!path.startsWith('/functions/')){const f0=join(dist,decodeURIComponent(path)),f=existsSync(f0)&&statSync(f0).isFile()?f0:join(dist,'index.html');return route.fulfill({status:200,contentType:mime[extname(f).slice(1)]||'application/octet-stream',body:readFileSync(f)});}
 const job=queue.then(async()=>{await role(uid);try{
 if(path.startsWith('/auth/v1/token'))return json({access_token:token,token_type:'bearer',expires_in:3600,expires_at:exp,refresh_token:'local-refresh',user});if(path==='/auth/v1/user')return json(user);
 if(path==='/rest/v1/rpc/ensure_own_user_profile')return json((await q('select * from users'))[0]);
 if(path==='/rest/v1/rpc/read_my_managed_external_flows')return json(await one('select read_my_managed_external_flows()'));
 if(path==='/rest/v1/rpc/read_my_managed_portal_observations')return json(await one('select read_my_managed_portal_observations()'));
 if(path==='/rest/v1/rpc/read_my_global_route_exceptions'&&globalSource)return json(await one('select read_my_global_route_exceptions()'));
 if(path==='/rest/v1/rpc/read_my_broker_cash_display_reviews'&&arcSource)return json(await one('select read_my_broker_cash_display_reviews()'));
 if(path==='/rest/v1/rpc/read_my_cross_refund_hold')return json({held:false,categories:[]});
 if(path.startsWith('/rest/v1/rpc/'))return json([]);
 if(path.startsWith('/rest/v1/')){if(!['GET','HEAD'].includes(req.method())){writes++;return json({message:'Read-only financial fixture'},403);}const tbl=path.split('/').at(-1);if(![...tables,'users'].includes(tbl))return json([]);let rows=await q('select * from public."'+tbl+'"');const filter=url.searchParams.get('id');if(filter?.startsWith('eq.'))rows=rows.filter(r=>r.id===filter.slice(3));if(req.method()==='HEAD')return route.fulfill({status:200,headers:{'content-range':rows.length?'0-'+(rows.length-1)+'/'+rows.length:'*/0'},body:''});return json(req.headers().accept?.includes('application/vnd.pgrst.object')?rows[0]??null:rows);}
 return json({},403);}catch(e){return json({message:e.message,code:'P0001'},403);}});queue=job.catch(()=>{});return job;});
 await page.goto(base+'/#Investments',{waitUntil:'domcontentloaded'});await page.locator('input[type=email]').fill('local-uat@localhost.invalid',{timeout:60000});await page.locator('input[type=password]').fill('local-only');await page.getByRole('button',{name:'Log In',exact:true}).click();
 const panel=page.getByRole('region',{name:'Reviewed managed external bank flows'}),currentPanel=page.getByRole('region',{name:'Reviewed managed provider screenshots'}),gapPanel=page.getByRole('region',{name:'Unmatched provider origin review'}),arcPanel=page.getByRole('region',{name:'Reviewed broker customer cash breakdown'});
 if(mode==='owner'){await panel.waitFor({timeout:60000});await currentPanel.waitFor({timeout:60000});if(arcSource){await arcPanel.waitFor({timeout:60000});await arcPanel.getByText(/Owner-confirmed managed cash component/).waitFor();const txt=await arcPanel.innerText();assert(txt.includes('NOT added again')&&txt.includes(arc.international_usd_exact+' USD'));}await currentPanel.getByText(/Separate detail values sum/).waitFor();if(globalSource){await gapPanel.waitFor({timeout:60000});await gapPanel.getByText(new RegExp(exceptions.unmatched_count+' unmatched deposits')).waitFor();assert.equal(await gapPanel.getByText(/origin unknown\./).count(),exceptions.unmatched_count);if(globalSource.owner_accepts_review_with_exceptions)await gapPanel.getByText(/Review closed with tracked exceptions by owner approval/).waitFor();}assert.equal(await currentPanel.getByText(/Source initial/).count(),sourcePortal.details.length);await panel.getByText(/distinct original bank occurrences/).waitFor();assert.equal(await panel.getByText(/source row \d+/).count(),m.flows.length);const txt=await panel.innerText();assert(txt.includes((sum/100n).toString()+'.'+String(sum%100n).padStart(2,'0')+' SAR'));assert(txt.includes('annual return remain N/A'));if(m.owner_attested_no_withdrawal_in_year)assert(txt.includes('Owner-confirmed annual withdrawal: none.'));assert(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth));await page.evaluate(()=>localStorage.setItem('finova_mask_sensitive_v1','1'));await page.reload({waitUntil:'domcontentloaded'});await panel.getByText('Source details hidden for privacy.').waitFor();}
 else{await page.getByRole('main',{name:'Main content'}).waitFor({timeout:60000});assert.equal(await panel.count(),0);assert.equal(await currentPanel.count(),0);assert.equal(await gapPanel.count(),0);assert.equal(await arcPanel.count(),0);}
 results.push({mode,width});console.log('PASS actual integrated managed external bank source',mode,width);await page.close();
 }
 await reset();assert.equal(writes,0);assert.deepEqual(await one('select recovered_bank_scope_snapshot($1)',[u]),before);
 }
 writeFileSync(join(dir,'managed-external-flow-uat-proof.json'),JSON.stringify({actualOriginalSource:true,issuerRows:p.rows.length,depositCount:report.deposit_count,depositMinor:report.deposit_minor,providerNativeWithdrawalTotal:null,ownerAttestedNoWithdrawal:report.owner_attested_no_withdrawal_in_year,sourceObservedPortfolios:current.details.length,sourceDetailTotalMinor:current.details_total_minor,sourceAggregateMinor:current.separate_aggregate_minor,globalUnmatchedCount:exceptions?.unmatched_count??null,globalUnmatchedSourceMinor:exceptions?.unmatched_source_minor??null,globalRelationshipClosure:exceptions?.relationship_closure??null,globalReviewAcceptedWithExceptions:exceptions?.review_accepted_with_exceptions??null,arcDisplayedCashMinor:arc?.total_minor??null,arcManagedCashMinor:arc?.managed_attributed_displayed_minor??null,arcLocalCount:arc?.local_rows?.length??null,arcFundCount:arc?.fund_rows?.length??null,annualRoi:null,financialPosting:false,results},null,2));
}catch(e){console.error(e.message,e.where??'',e.stack);process.exitCode=1;}finally{if(browser)await browser.close();await reset();await db.close();}
