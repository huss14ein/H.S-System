/** Local synthetic proof of the three observed statement object RLS predicates.
 * No provider request, no actual file contents, no actual user or owner ID,
 * no provider ACL assumptions, and no production mutations. */
import {PGlite} from '@electric-sql/pglite';
import assert from 'node:assert/strict';
const db=new PGlite();
const run=async sql=>db.exec(sql);
const query=async sql=>(await db.query(sql)).rows;
const count=async sql=>Number((await query(sql))[0].count);
const owner='00000000-0000-4000-8000-000000000001';
const other='00000000-0000-4000-8000-000000000002';
try{
 await run(`create schema auth;
 create schema storage;
 create role anon;
 create role authenticated;
 create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid$$;
 CREATE OR REPLACE FUNCTION storage.foldername(name text)
 RETURNS text[]
 LANGUAGE sql
 IMMUTABLE PARALLEL SAFE
AS $function$
    SELECT (string_to_array(name, '/'))[1 : array_length(string_to_array(name, '/'), 1) - 1]
$function$;
 create table storage.objects(bucket_id text not null,name text not null,primary key(bucket_id,name));
 alter table storage.objects enable row level security;
 grant usage on schema storage,auth to anon,authenticated;
 grant select,insert,update,delete on storage.objects to anon,authenticated;`);
 const [folder]=await query("select md5(pg_get_functiondef('storage.foldername(text)'::regprocedure)) hash");
 assert.equal(folder.hash,'f49c19d087a2043ed7a464a75066ad6f');
 const pred="((bucket_id = 'financial-statements'::text) AND ((storage.foldername(name))[1] = (auth.uid())::text))";
 await run(`create policy financial_statements_read_own on storage.objects for select to authenticated using (${pred});
 create policy financial_statements_insert_own on storage.objects for insert to authenticated with check (${pred});
 create policy financial_statements_delete_own on storage.objects for delete to authenticated using (${pred});
 insert into storage.objects values ('financial-statements','${owner}/source.pdf'),('financial-statements','${other}/source.pdf'),('other','${owner}/source.pdf');`);
 const policies=await query("select polname,polcmd,polpermissive,pg_get_expr(polqual,polrelid) u,pg_get_expr(polwithcheck,polrelid) w,array(select pg_get_userbyid(x) from unnest(polroles) x) roles from pg_policy where polrelid='storage.objects'::regclass order by polname");
 assert.deepEqual(policies.map(p=>[p.polname,p.polcmd,p.polpermissive,p.u,p.w,p.roles]),[
 ['financial_statements_delete_own','d',true,pred,null,['authenticated']],
 ['financial_statements_insert_own','a',true,null,pred,['authenticated']],
 ['financial_statements_read_own','r',true,pred,null,['authenticated']],
 ]);
 await run("set role anon; select set_config('request.jwt.claim.sub','',false)");
 assert.equal(await count('select count(*) from storage.objects'),0);
 await assert.rejects(()=>run("insert into storage.objects values ('financial-statements','anonymous/x.pdf')"),/row-level security/);
 await run(`reset role;set role authenticated;select set_config('request.jwt.claim.sub','${owner}',false)`);
 assert.equal(await count('select count(*) from storage.objects'),1);
 await assert.rejects(()=>run(`insert into storage.objects values ('financial-statements','${other}/cross.pdf')`),/row-level security/);
 await assert.rejects(()=>run(`insert into storage.objects values ('other','${owner}/foreign.pdf')`),/row-level security/);
 await run(`insert into storage.objects values ('financial-statements','${owner}/new.pdf')`);
 assert.equal(await count('select count(*) from storage.objects'),2);
 assert.equal((await query(`update storage.objects set name='${owner}/overwrite.pdf' where name='${owner}/source.pdf' returning name`)).length,0);
 assert.equal((await query(`delete from storage.objects where name='${other}/source.pdf' returning name`)).length,0);
 assert.equal((await query(`delete from storage.objects where name='${owner}/new.pdf' returning name`)).length,1);
 await run("reset role");
 assert.equal(await count('select count(*) from storage.objects'),3);
 console.log(JSON.stringify({status:'PASS synthetic statement storage boundary',providerFoldernameFingerprint:folder.hash,sourcePolicyPredicates:3,anonymous:'denied',ownReadInsertDelete:'allowed',crossOwnerReadInsertDelete:'denied',wrongBucket:'denied',updateWithoutPolicy:'denied',sourceObjectsRead:0,actualFileBytesRead:0,actualRecovery:false}));
}finally{await db.close()}
