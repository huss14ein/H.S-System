// TEST ONLY: local exact security role proof + built full app; no live account or endpoint changes.
import {PGlite} from '@electric-sql/pglite';
import {chromium} from 'playwright';
import assert from 'node:assert/strict';
import {readFileSync,writeFileSync,existsSync,statSync} from 'node:fs';
import {join,extname} from 'node:path';
const [scopePath,dist,output,rpcScopePath]=process.argv.slice(2),scope=JSON.parse(readFileSync(scopePath,'utf8'));
assert(scope.all_rls_enabled);assert(scope.tableNames.length===scope.observed_count);
const id=n=>'00000000-0000-4000-8000-'+String(n).padStart(12,'0'),owner=id(1),member=id(2),pending=id(3),rejected=id(4),unapprovedAdmin=id(5),revoked=id(6),newSignup=id(7),mfa=id(8),db=new PGlite(),q=(s,v=[])=>db.query(s,v).then(r=>r.rows),one=async(s,v=[])=>Object.values((await q(s,v))[0])[0];
const reset=()=>db.exec('reset role'),sid=u=>id(Number(u.slice(-4))+100),role=async(u,r='authenticated',aal='aal1')=>{await reset();await q("select set_config('app.uid',$1,false),set_config('app.jwt',$2,false)",[u??'',JSON.stringify({sub:u,role:r,session_id:u?sid(u):null,aal})]);await db.exec('set role '+r);};
const request=async(method,path)=>q("select set_config('request.method',$1,false),set_config('request.path',$2,false)",[method,path]);
let browser;
try{
 await db.exec(`create role anon;create role authenticated;create role service_role;create role authenticator;create schema auth;create schema storage;
 create table auth.users(id uuid primary key,created_at timestamptz,email text,raw_user_meta_data jsonb);
 create table auth.sessions(id uuid primary key,user_id uuid,not_after timestamptz);
 create table auth.mfa_factors(id uuid primary key,user_id uuid,status text);
 create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('app.uid',true),'')::uuid$$;
 create function auth.jwt() returns jsonb language sql stable as $$select coalesce(nullif(current_setting('app.jwt',true),'')::jsonb,'{}'::jsonb)$$;
 grant usage on schema auth to anon,authenticated,service_role;grant execute on function auth.uid(),auth.jwt() to anon,authenticated,service_role;
 create table public.users(id uuid primary key,created_at timestamptz default now(),name text,email text,role text,approved bool,signup_rejected bool default false);
 create table public.accounts(id uuid primary key,user_id uuid,name text,type text,currency text,balance numeric,owner text);
 create table storage.objects(id uuid primary key,owner uuid,name text);
 grant usage on schema storage to authenticated,anon;grant select,insert,update,delete on storage.objects to authenticated,anon;
 alter table storage.objects enable row level security;create policy original_storage_policy on storage.objects for all to authenticated using(owner=auth.uid()) with check(owner=auth.uid());
 alter table public.users enable row level security;grant select,insert,update,delete on public.users to authenticated,anon;
 create function public.is_admin_user() returns boolean language sql stable security definer as $$select exists(select 1 from public.users where id=auth.uid() and lower(role)='admin')$$;
 create policy users_admin_select_all on public.users for select using(public.is_admin_user());create policy users_admin_update_approved on public.users for update using(public.is_admin_user()) with check(public.is_admin_user());create policy users_select_own on public.users for select using(id=auth.uid());
 create function public.set_updated_at() returns trigger language plpgsql as $$begin return new;end$$;
 create function public.reconciliation_adjustments_immutable() returns trigger language plpgsql as $$begin return new;end$$;
 create function public.apply_approved_transaction_to_category_id(p uuid,v numeric) returns void language plpgsql as $$begin return;end$$;
 create function public.apply_approved_transaction_to_category(p text,v numeric) returns void language plpgsql as $$begin return;end$$;
 create function public.sync_budget_shared_transactions() returns trigger language plpgsql security definer as $$begin return new;end$$;`);
 for(const [i,u,r,approved,rejectedFlag] of [[1,owner,'Admin',true,false],[2,member,'Restricted',true,false],[3,pending,'Restricted',false,false],[4,rejected,'Admin',true,true],[5,unapprovedAdmin,'Admin',false,false],[6,revoked,'Restricted',true,false],[8,mfa,'Restricted',true,false]]){
  await q("insert into auth.users values($1,$2,'test@localhost.invalid','{}')",[u,'2026-01-'+String(i).padStart(2,'0')+'T00:00:00Z']);await q("insert into public.users(id,name,email,role,approved,signup_rejected) values($1,'Synthetic','test@localhost.invalid',$2,$3,$4)",[u,r,approved,rejectedFlag]);if(u!==revoked)await q("insert into auth.sessions values($1,$2,'2099-01-01')",[sid(u),u]);
 }
 await q("insert into auth.mfa_factors values($1,$2,'verified')",[id(200),mfa]);
 for(const t of scope.tableNames.filter(x=>x!=='users')){
   assert(/^[a-zA-Z0-9_]+$/.test(t));
   await db.exec('create table if not exists public."'+t+'"(id uuid primary key,user_id uuid);alter table public."'+t+'" enable row level security;grant select,insert,update,delete on public."'+t+'" to authenticated,anon;create policy original_owner_policy on public."'+t+'" for all to authenticated using(user_id=auth.uid()) with check(user_id=auth.uid());');
 }
 await db.exec('create policy test_shared_pending_read on public.accounts for select to authenticated using(user_id=\''+owner+'\'::uuid);');
 for(const u of [owner,member,pending,rejected,revoked,mfa]){
   await q("insert into public.accounts values($1,$2,'Synthetic private account','Checking','SAR',100,'')",[id(Number(u.slice(-4))+300),u]);await q("insert into storage.objects values($1,$2,'synthetic-private')",[id(Number(u.slice(-4))+400),u]);
 }
 const pre=await q('select id,role,approved,signup_rejected from public.users order by id');
 await db.exec(readFileSync('supabase/test-only/finova_approved_principal_boundary.sql','utf8'));
 assert.deepEqual(await q('select id,role,approved,signup_rejected from public.users order by id'),pre);
 // Representative direct-RPC signatures: original body can read across rows as definer,
 // so the approval check has to work independently from REST pre-request and RLS.
 await db.exec(`create function public.synthetic_rpc_scalar(p numeric default 2) returns numeric language sql stable security definer as $$select p+3$$;
 create function public.synthetic_rpc_scalar(p text) returns text language sql stable security definer as $$select p||'-ok'$$;
 create function public.synthetic_rpc_table(p numeric default 4) returns table(amount numeric) language sql stable security definer as $$select p$$;
 create function public.synthetic_rpc_rows() returns setof public.accounts language sql stable security definer as $$select * from public.accounts where user_id=auth.uid()$$;
 create function public.synthetic_rpc_void() returns void language plpgsql security definer as $$begin return;end$$;
 revoke all on function public.synthetic_rpc_scalar(numeric),public.synthetic_rpc_scalar(text),public.synthetic_rpc_table(numeric),public.synthetic_rpc_rows(),public.synthetic_rpc_void() from public;
 grant execute on function public.synthetic_rpc_scalar(numeric),public.synthetic_rpc_scalar(text),public.synthetic_rpc_table(numeric),public.synthetic_rpc_rows(),public.synthetic_rpc_void() to authenticated;
 grant execute on function public.synthetic_rpc_scalar(numeric) to service_role;`);
 const liveSignatures=rpcScopePath?JSON.parse(readFileSync(rpcScopePath,'utf8')):[];
 const actualSyntheticNames=[];
 for(const r of liveSignatures){
   assert(/^[a-z_][a-z0-9_]+$/.test(r.proname));
   if((await q("select p.oid from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname=$1",[r.proname])).length)continue;
   // The schema metadata is source-derived; bodies here are intentionally synthetic.
   assert(!/[;\x00]/.test(r.args+r.result));
   const body=r.trigger?'begin return new;end':r.is_set?'begin return;end':r.result==='jsonb'?"begin return '{\"synthetic\":true}'::jsonb;end":r.result==='boolean'?'begin return true;end':'begin return null;end';
   await db.exec('create function public.'+r.proname+'('+r.args+') returns '+r.result+' language plpgsql '+(r.volatility==='s'?'stable':'volatile')+' security definer as $test$'+body+'$test$');
   if(!r.trigger)actualSyntheticNames.push(r.proname);
 }
 const publicOid=await one("select 'public.synthetic_rpc_scalar(numeric)'::regprocedure::oid::text");
 await db.exec(readFileSync('supabase/test-only/finova_direct_rpc_approval_boundary.sql','utf8'));
 assert.equal(await one("select 'public.synthetic_rpc_scalar(numeric)'::regprocedure::oid::text"),publicOid);
 const guardedCount=await one("select count(*)::int from finova_security.guarded_rpc_inventory where original_name like 'synthetic_rpc_%'");
 assert.equal(guardedCount,5);
 if(liveSignatures.length){
  const liveGuarded=await one("select count(*)::int from finova_security.guarded_rpc_inventory where original_name=any($1::text[])",[actualSyntheticNames]);
  assert.equal(liveGuarded,actualSyntheticNames.length);
  const calls=await q("select p.proname, array(select format_type(t,null) from unnest(p.proargtypes::oid[]) t) types from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname=any($1::text[])",[actualSyntheticNames]);
  for(const r of calls){
    const sql='select * from public.'+r.proname+'('+r.types.map(t=>'null::'+t).join(',')+')';
    await role(member);await q(sql);
    for(const u of [pending,revoked]){await role(u);await assert.rejects(q(sql),/Approved current session/);}
  }
  await reset();console.log('PASS all '+liveGuarded+' ordinary direct RPC source-derived signatures (synthetic bodies), approved/pending/revoked and public OID preserved');
 }

 for(const u of [pending,rejected,unapprovedAdmin,revoked,mfa]){
   await role(u);await assert.rejects(q('select public.synthetic_rpc_scalar()'),/Approved current session/);
   await assert.rejects(q('select * from public.synthetic_rpc_table()'),/Approved current session/);
   await assert.rejects(q('select * from public.synthetic_rpc_rows()'),/Approved current session/);
   await assert.rejects(q('select public.synthetic_rpc_void()'),/Approved current session/);
 }
 await role(member);assert.equal(Number(await one('select public.synthetic_rpc_scalar()')),5);
 assert.equal(Number(await one('select public.synthetic_rpc_scalar(p=>7::numeric)')),10);
 assert.equal(await one("select public.synthetic_rpc_scalar('x'::text)"),'x-ok');
 assert.equal(Number(await one('select amount from public.synthetic_rpc_table()')),4);
 assert.equal((await q('select * from public.synthetic_rpc_rows()')).length,1);
 await q('select public.synthetic_rpc_void()');
 await assert.rejects(q('select finova_security.synthetic_rpc_scalar()'),/permission denied/);
 await role(null,'anon');await assert.rejects(q('select public.synthetic_rpc_scalar()'),/permission denied/);
 await role(null,'service_role');assert.equal(Number(await one('select public.synthetic_rpc_scalar()')),5);
 await assert.rejects(q('select public.synthetic_rpc_void()'),/permission denied/);
 await reset();
 console.log('PASS guarded direct RPC scalar/overload/default/table/setof/void contracts; pending/rejected/revoked/MFA denial outside REST');

 await db.exec('create trigger test_signup after insert on auth.users for each row execute function public.handle_new_user()');
 await q("insert into auth.users values($1,'2026-12-26','new@localhost.invalid','{}')",[newSignup]);await q("insert into auth.sessions values($1,$2,'2099-01-01')",[sid(newSignup),newSignup]);
 assert.equal((await q('select role,approved from public.users where id=$1',[newSignup]))[0].role,'Restricted');
 const policyCount=await one("select count(*)::int from pg_policies where schemaname='public' and policyname='finova_approved_principal_boundary'");assert.equal(policyCount,scope.observed_count-1);
 // Pending and rejected identities cannot gain roles or open financial data through direct RLS or API paths.
 for(const u of [pending,rejected,unapprovedAdmin,newSignup]){
  await role(u);assert.equal(await one('select public.finova_approved_session()'),false);assert.equal(await one('select public.is_admin_user()'),false);assert.equal((await q('select * from accounts')).length,0);assert.equal((await q('select * from storage.objects')).length,0);
  await request('POST','/rpc/ensure_own_user_profile');await q('select public.finova_approval_pre_request()');const row=await one('select to_jsonb(public.ensure_own_user_profile())');assert.equal(row.id,u);
  assert.equal(row.approved,u===rejected); // rejected contradictory row never receives effective approval
  await request('GET','/users');await q('select public.finova_approval_pre_request()');assert.equal((await q('select * from users')).length,1);
  await request('POST','/rpc/get_shared_accounts_for_me');await assert.rejects(q('select public.finova_approval_pre_request()'),/Approved current session/);
  await request('POST','/rpc/commit_exact_execution_evidence_batch');await assert.rejects(q('select public.finova_approval_pre_request()'),/Approved current session/);
  await assert.rejects(q("update users set role='Admin',approved=true where id=$1",[u]),/permission denied/);
  await assert.rejects(q('select public.approve_signup_user($1)',[newSignup]),/Approved administrator/);
 }
 await role(revoked);assert.equal(await one('select public.finova_approved_session()'),false);await request('POST','/rpc/ensure_own_user_profile');await assert.rejects(q('select public.finova_approval_pre_request()'),/Current verified identity session/);assert.equal((await q('select * from accounts')).length,0);
 await role(mfa,'authenticated','aal1');assert.equal(await one('select public.finova_approved_session()'),false);await request('GET','/accounts');await assert.rejects(q('select public.finova_approval_pre_request()'),/Approved current session/);
 await role(mfa,'authenticated','aal2');assert.equal(await one('select public.finova_approved_session()'),true);assert((await q('select * from accounts')).some(x=>x.user_id===mfa));
 await role(member);assert.equal(await one('select public.finova_approved_session()'),true);assert.equal(await one('select public.is_admin_user()'),false);await request('GET','/accounts');await q('select public.finova_approval_pre_request()');assert((await q('select * from accounts')).some(x=>x.user_id===member));await assert.rejects(q('select public.approve_signup_user($1)',[pending]),/Approved administrator/);
 await role(owner);assert.equal(await one('select public.is_admin_user()'),true);assert.equal(await one('select public.reject_signup_user($1)',[owner]),false);assert.equal(await one('select public.approve_signup_user($1)',[pending]),true);
 await role(pending);assert.equal(await one('select public.finova_approved_session()'),true);await role(owner);assert.equal(await one('select public.reject_signup_user($1)',[pending]),true);
 await role(pending);assert.equal(await one('select public.finova_approved_session()'),false);
 // Even removal of all current administrator privileges cannot bootstrap a new one.
 await reset();await q("update public.users set approved=false where id=$1",[owner]);await role(newSignup);const after=await one('select to_jsonb(public.ensure_own_user_profile())');assert.equal(after.role,'Restricted');assert.equal(after.approved,false);
 await reset();await q("update public.users set approved=true where id=$1",[owner]);
 await role(null,'anon');await request('GET','/accounts');await assert.rejects(q('select public.finova_approval_pre_request()'),/Sign in required/);
 await reset();console.log('PASS database metadata-scope restrictive policies, owner preserved, no bootstrap escalation, pending/rejected/revoked/MFA and anonymous denial, explicit admin approval only');
 const results=[];
 if(dist){
 const base='http://127.0.0.1:5413',mime={mjs:'application/javascript',js:'application/javascript',css:'text/css',html:'text/html',svg:'image/svg+xml',json:'application/json',png:'image/png',woff2:'font/woff2'},jwt=p=>Buffer.from(JSON.stringify(p)).toString('base64url');
 browser=await chromium.launch({executablePath:process.env.FINOVA_TEST_CHROMIUM??'/tmp/chromium',headless:true,args:['--no-sandbox','--disable-dev-shm-usage']});
 for(const [label,u,allowed] of [['owner',owner,true],['member',member,true],['pending',newSignup,false],['rejected',rejected,false],['unapprovedAdmin',unapprovedAdmin,false],['revoked',revoked,false]]){
 for(const width of [390,1280]){
  const page=await browser.newPage({viewport:{width,height:900}});let queue=Promise.resolve(),financialRead=0,financialWrite=0,blocked=0;
  const user={id:u,aud:'authenticated',role:'authenticated',email:'test@localhost.invalid',email_confirmed_at:'2026-12-24T00:00:00Z',app_metadata:{provider:'email',providers:['email']},user_metadata:{},created_at:'2026-12-24T00:00:00Z'},exp=Math.floor(Date.now()/1000)+3600,token=jwt({alg:'HS256',typ:'JWT'})+'.'+jwt({sub:u,aud:'authenticated',role:'authenticated',exp,aal:'aal1',session_id:sid(u)})+'.localtest';
  await page.route('**/*',route=>{const req=route.request(),url=new URL(req.url()),path=url.pathname;if(url.origin!==base)return route.abort();const json=(b,status=200)=>route.fulfill({status,contentType:'application/json',body:JSON.stringify(b)});
   if(!path.startsWith('/auth/')&&!path.startsWith('/rest/')&&!path.startsWith('/functions/')){const f0=join(dist,decodeURIComponent(path)),f=existsSync(f0)&&statSync(f0).isFile()?f0:join(dist,'index.html');return route.fulfill({status:200,contentType:mime[extname(f).slice(1)]||'application/octet-stream',body:readFileSync(f)});}
   const job=queue.then(async()=>{await role(u);try{
    if(path.startsWith('/auth/v1/token'))return json({access_token:token,token_type:'bearer',expires_in:3600,expires_at:exp,refresh_token:'local-refresh',user});if(path==='/auth/v1/user')return json(user);
    if(path.startsWith('/rest/v1/')){const apiPath=path.slice('/rest/v1'.length);await request(req.method(),apiPath);try{await q('select public.finova_approval_pre_request()')}catch(e){blocked++;return json({message:e.message,code:'42501'},403);}
     if(apiPath==='/rpc/ensure_own_user_profile')return json(await one('select to_jsonb(public.ensure_own_user_profile())'));
     if(apiPath==='/rpc/read_finova_approved_access')return json(await one('select public.read_finova_approved_access()'));
     if(apiPath==='/rpc/read_my_cross_refund_hold')return json({held:false,categories:[]});
     if(apiPath.startsWith('/rpc/'))return json([]);
     const table=apiPath.slice(1);if(!['users',...scope.tableNames].includes(table))return json([]);
     if(!['GET','HEAD'].includes(req.method())){financialWrite++;return json({message:'Read-only UAT'},403);}
     if(table!=='users')financialRead++;let rows=await q('select * from public."'+table+'"');const target=url.searchParams.get('id');if(target?.startsWith('eq.'))rows=rows.filter(x=>x.id===target.slice(3));
     if(req.method()==='HEAD')return route.fulfill({status:200,headers:{'content-range':rows.length?'0-'+(rows.length-1)+'/'+rows.length:'*/0'},body:''});return json(req.headers().accept?.includes('application/vnd.pgrst.object')?rows[0]??null:rows);
    }return json({},403);
   }catch(e){return json({message:e.message,code:'P0001'},403);}});queue=job.catch(()=>{});return job;});
  await page.goto(base+'/#Investments',{waitUntil:'domcontentloaded'});
  await page.locator('input[type=email]').fill('test@localhost.invalid',{timeout:60000});await page.locator('input[type=password]').fill('local-only');await page.getByRole('button',{name:'Log In',exact:true}).click();
  if(allowed){await page.getByRole('main',{name:'Main content'}).waitFor({timeout:60000});for(let i=0;i<80&&financialRead===0;i++)await new Promise(r=>setTimeout(r,125));assert(financialRead>0);
    if(label==='member'&&width===1280){
      await queue;await reset();await q("update auth.sessions set not_after='2000-01-01' where id=$1",[sid(u)]);
      await page.evaluate(()=>window.dispatchEvent(new Event('pageshow')));
      await page.getByRole('heading',{name:'Connection issue'}).waitFor({timeout:45000});
      assert.equal(await page.getByRole('main',{name:'Main content'}).count(),0);
      await queue;await reset();await q("update auth.sessions set not_after='2099-01-01' where id=$1",[sid(u)]);
      console.log('PASS previously approved member session revoked while app open; protected UI removed on recheck');
    }
  }
  else{await page.getByRole('heading',{name:/Account pending approval|Signup not approved|Setup required|Connection issue/i}).first().waitFor({timeout:60000});assert.equal(await page.getByRole('main',{name:'Main content'}).count(),0);assert.equal(financialRead,0);}
  assert.equal(financialWrite,0);results.push({label,width,allowed,financialRead,blocked});console.log('PASS actual built app approval boundary',label,width);await page.close();
 }}
 }
 if(output)writeFileSync(output,JSON.stringify({sourceSchemaNamesOnly:scope.observed_count,restrictivePublicPolicies:policyCount,ownerAndMemberVerified:true,allTestsSynthetic:true,unauthorizedNoAccess:true,guardedDirectRpcSignatures:guardedCount,sourceDerivedOrdinaryRpcSignatures:actualSyntheticNames.length,results},null,2));
 }finally{if(browser)await browser.close();await reset();await db.close();}
