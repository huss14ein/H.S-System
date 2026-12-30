import {chromium} from 'playwright';import {existsSync,statSync} from 'node:fs';import {join,extname} from 'node:path';import {PGlite} from '@electric-sql/pglite';import {readFileSync} from 'node:fs';import {createHash,randomUUID} from 'node:crypto';import assert from 'node:assert/strict';const root=process.cwd(),owner='00000000-0000-4000-8000-000000000001',member='00000000-0000-4000-8000-000000000002',bank=randomUUID();const actual=false,db=new PGlite();const q=(sql,p=[])=>db.query(sql,p),one=async(sql,p=[])=>Object.values((await q(sql,p)).rows[0])[0],role=async(r,u)=>{await db.exec('reset role');await q("select set_config('app.uid',$1,false)",[u]);await db.exec('set role '+r)};
try{await db.exec(`create schema auth;create role anon;create role authenticated;create role service_role;create table auth.users(id uuid primary key);insert into auth.users values('${owner}'),('${member}');create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('app.uid',true),'')::uuid $$;grant usage on schema auth to authenticated;grant execute on function auth.uid() to authenticated;create table users(id uuid primary key,role text,approved boolean,signup_rejected boolean);insert into users values('${owner}','Admin',true,false),('${member}','Member',true,false);create table liabilities(id uuid primary key,user_id uuid,name text,type text,amount numeric(18,4),status text);create table accounts(id uuid primary key,user_id uuid,name text,type text,currency text,balance numeric);create table transactions(id uuid primary key,user_id uuid,"accountId" uuid,date date,description text,amount numeric(18,4),status text,type text,category text,"transferGroupId" uuid,transfer_group_id uuid,"recurringId" uuid,recurring_id uuid,reconciliation_adjustment_id uuid);create function public.deny_exact_execution_evidence_mutation() returns trigger language plpgsql as $$begin raise exception 'Immutable evidence';end;$$;`);
await db.exec(readFileSync(root+'/supabase/migrations/20260424120000_add_installment_payments_core.sql','utf8'));await db.exec(readFileSync(root+'/supabase/test-only/recovered_imported_installment_obligations.sql','utf8'));await db.exec(readFileSync(root+'/supabase/test-only/recovered_bnpl_lifecycle.sql','utf8'));await db.exec(readFileSync(root+'/supabase/test-only/recovered_bnpl_grouped_settlements.sql','utf8'));await role('authenticated',owner);
const day=new Date().toISOString().slice(0,10),base='http://127.0.0.1:5421',dist='dist';
const plans=[randomUUID(),randomUUID()];
for(const [i,p] of plans.entries())await one('select create_bnpl_lifecycle_plan($1,$2,$3,$4,$5,$6,$7::jsonb)',[p,'TAMARA','SAR','synthetic-order-'+i,'Merchant '+(i?'B':'A'),'Shopping',JSON.stringify([{due:day,minor:i?'20001':'10002'}])]);
await db.exec('reset role');
const tx=randomUUID(),transaction={id:tx,user_id:owner,accountId:bank,date:day,description:'Tamara grouped payment',amount:-300.03,status:'Approved',type:'expense',category:'Installments'};
await q('insert into accounts values($1,$2,$3,$4,$5,$6)',[bank,owner,'Synthetic checking','Checking','SAR','5000.00']);
await q('insert into transactions(id,user_id,"accountId",date,description,amount,status,type,category) values($1,$2,$3,$4,$5,$6,$7,$8,$9)',[tx,owner,bank,day,transaction.description,transaction.amount,transaction.status,transaction.type,transaction.category]);await role('authenticated',owner);
const exp=Math.floor(Date.now()/1000)+3600,encode=x=>Buffer.from(JSON.stringify(x)).toString('base64url');
const user={id:owner,aud:'authenticated',role:'authenticated',email:'owner@local.test',email_confirmed_at:day+'T00:00:00Z',app_metadata:{provider:'email'},user_metadata:{},created_at:day+'T00:00:00Z'};
const session={access_token:encode({alg:'HS256',typ:'JWT'})+'.'+encode({sub:owner,role:'authenticated',exp,email:user.email})+'.synthetic',refresh_token:'synthetic-refresh',token_type:'bearer',expires_in:3600,expires_at:exp,user};
const profile={id:owner,role:'Admin',approved:true,signup_rejected:false};
const mime={js:'application/javascript',css:'text/css',html:'text/html',svg:'image/svg+xml',json:'application/json',png:'image/png',woff2:'font/woff2'};
let posts=0,financialWrites=0;
const browser=await chromium.launch({executablePath:process.env.FINOVA_CHROMIUM??'/usr/bin/chromium',headless:true,args:['--no-sandbox','--disable-dev-shm-usage']});
try{
for(const [index,width] of [390,1280].entries()){
const page=await browser.newPage({viewport:{width,height:900}});
await page.route('**/*',async route=>{
  const req=route.request(),url=new URL(req.url()),p=url.pathname;if(url.origin!==base)return route.abort();
  const json=(b,status=200)=>route.fulfill({status,contentType:'application/json',body:JSON.stringify(b)});
  if(p==='/auth/v1/token')return json(session);if(p==='/auth/v1/user')return json(user);
  if(p==='/rest/v1/rpc/ensure_own_user_profile')return json(profile);
  if(p==='/rest/v1/rpc/read_my_bnpl_lifecycle')return json(await one('select read_my_bnpl_lifecycle()'));
  if(p==='/rest/v1/rpc/read_my_bnpl_group_settlements')return json(await one('select read_my_bnpl_group_settlements()'));
  if(p==='/rest/v1/rpc/apply_bnpl_group_settlement'){posts++;const b=req.postDataJSON();try{return json(await one('select apply_bnpl_group_settlement($1,$2::jsonb)',[b.p_id,JSON.stringify(b.p_req)]));}catch(e){return json({message:e.message},400);}}
  if(p.startsWith('/rest/v1/rpc/'))return json([]);
  if(p==='/rest/v1/transactions'&&req.method()==='GET')return json([transaction]);
  if(p==='/rest/v1/accounts'&&req.method()==='GET')return json([{id:bank,name:'Synthetic checking',user_id:owner,type:'Checking',currency:'SAR',balance:5000}]);
  if(p.startsWith('/rest/v1/')){if(!['GET','HEAD'].includes(req.method())){financialWrites++;return json({error:'Synthetic read-only transaction fixture'},403);}if(p==='/rest/v1/users')return json(url.searchParams.get('approved')==='eq.false'?[]:profile);return json(req.headers().accept?.includes('application/vnd.pgrst.object')?null:[]);}
  if(p.startsWith('/functions/'))return json({},403);
  const path=join(dist,decodeURIComponent(p));const file=existsSync(path)&&statSync(path).isFile()?path:join(dist,'index.html');return route.fulfill({status:200,contentType:mime[extname(file).slice(1)]??'application/octet-stream',body:readFileSync(file)});
});
await page.goto(base+'/#Installments',{waitUntil:'domcontentloaded'});await page.locator('input[type=email]').fill(user.email,{timeout:60000});await page.locator('input[type=password]').fill('SyntheticPassword123!');await page.getByRole('button',{name:'Log In',exact:true}).click();
const summary=page.getByText(/^Grouped provider settlement \(/);await summary.waitFor({timeout:60000});await summary.click();
const form=page.getByRole('form',{name:'Grouped provider settlement'});await form.waitFor();
if(index===0){
 await form.getByLabel('Existing approved posting').selectOption(tx);
 await form.getByLabel('Provider receipt reference').fill('Synthetic grouped receipt');
 await form.getByLabel('Receipt SHA-256',{exact:true}).fill('b'.repeat(64));
 await form.getByLabel('Merchant A installment 1 allocation').fill('100.02');
 await form.getByLabel('Merchant B installment 1 allocation').fill('199.99');
 await form.getByLabel('Merchant A source receipt occurrence').fill('1');
 await form.getByLabel('Merchant B source receipt occurrence').fill('2');
 await form.getByRole('checkbox').check();assert.equal(await form.getByRole('button',{name:'Save grouped settlement'}).isEnabled(),false);
 await form.getByLabel('Merchant B installment 1 allocation').fill('200.01');
 await form.getByRole('checkbox').check();assert.equal(await form.getByRole('button',{name:'Save grouped settlement'}).isEnabled(),true);
 await form.getByRole('button',{name:'Save grouped settlement'}).click();
 await page.getByText('Outstanding SAR: 0.00 SAR',{exact:false}).waitFor({timeout:20000});
 assert.equal(posts,1);assert.equal((await one('select read_my_bnpl_group_settlements()')).length,1);
 assert.equal((await one('select read_my_bnpl_lifecycle()')).reduce((n,p)=>n+Number(p.remaining_minor),0),0);
}else{
 await page.getByText('Outstanding SAR: 0.00 SAR',{exact:false}).waitFor({timeout:20000});
 assert.match(await summary.innerText(),/\(1\)/);
 assert.equal(await form.getByLabel('Existing approved posting').locator('option').filter({hasText:'Tamara grouped payment'}).count(),0);
}
const size=await page.evaluate(()=>({scroll:document.documentElement.scrollWidth,client:document.documentElement.clientWidth}));assert(size.scroll<=size.client+3,JSON.stringify(size));
await page.close();console.log('PASS application route on viewport',width);
}
assert.equal(financialWrites,0);await db.exec('reset role');assert.equal(await one('select count(*)::int from transactions'),1);assert.equal(await one('select balance::text from accounts'),'5000.00');console.log('PASS one actual synthetic posting, exact allocation form, persisted two-plan closure, mobile and desktop');
}finally{await browser.close()}
}catch(e){console.error('ERROR',e.message,e.detail,e.where);process.exitCode=1}finally{await db.close()}
