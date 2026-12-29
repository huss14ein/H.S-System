// TEST ONLY — actual CREATE TABLE constraints from the 20 newly reviewed candidate
// source migrations. Two parent roots and auth identities are synthetic prerequisites;
// no production rows, no actual source-approval replay or outside writes.
import {PGlite} from '@electric-sql/pglite';
import {readFileSync} from 'node:fs';
import {createHash,randomBytes} from 'node:crypto';
import assert from 'node:assert/strict';
import {captureOwnerArchive,catalog} from './backup/owner-recovery.mjs';
import {sealOwnerArchive,recoverSealedOwnerArchiveToOfflineTarget} from './backup/sealed-owner-archive.mjs';
const maps={
 finova_decision_replay_sources:['finova_decision_replay_reviews','finova_decision_replay_confirmations'],
 finova_decision_simulator_sources:['finova_decision_source_reviews','finova_decision_source_confirmations'],
 finova_native_fund_economic_activation:['finova_fund_external_cash_members'],
 finova_issuer_equity_workbook_observations:['finova_issuer_equity_workbook_reviews','finova_issuer_equity_workbook_confirmations'],
 finova_reviewed_technical_series:['finova_ta_series_reviews','finova_ta_series_confirmations','finova_ta_series_commits'],
 recovered_broker_cash_display_review:['recovered_broker_cash_display_reviews','recovered_broker_cash_display_confirms'],
 recovered_global_route_exceptions:['recovered_global_route_exception_reviews','recovered_global_route_exception_confirms'],
 recovered_managed_external_flow_review:['recovered_managed_external_flow_reviews','recovered_managed_external_flow_confirms'],
 recovered_retirement_contribution_history:['retirement_contribution_history_reviews','retirement_contribution_history_confirmations','retirement_contribution_history_commits','retirement_contribution_history_voids']
};
const roots=['finova_fund_economic_postings','retirement_provider_plans'],ddls=new Map();
for(const [file,names] of Object.entries(maps)){
 const sql=readFileSync('supabase/test-only/'+file+'.sql','utf8');
 for(const name of names){const re=new RegExp('create\\s+table\\s+public\\.'+name+'\\s*\\([\\s\\S]*?;','i'),m=sql.match(re);assert(m,'Actual migration DDL missing '+name);ddls.set(name,m[0]);}
}
assert.equal(ddls.size,20);
const todo=new Map(ddls),ordered=[];
while(todo.size){let advance=false;for(const [name,sql] of todo){if([...sql.matchAll(/references\s+public\.([a-z_]+)\s*\(/gi)].some(m=>m[1]!==name&&todo.has(m[1])))continue;ordered.push([name,sql]);todo.delete(name);advance=true;}assert(advance,'Candidate DDL dependencies cyclic');}
const id=n=>'00000000-0000-4000-8000-'+String(n).padStart(12,'0'),u=id(1),v=id(2),cust=id(3),review=id(4),uid=id(11),vid=id(12);
const q=(d,s,p=[])=>d.query(s,p).then(x=>x.rows),n=x=>'"'+x.replaceAll('"','""')+'"',t=x=>'public.'+n(x),hash=x=>createHash('sha256').update(x).digest('hex'),source=new PGlite(),target=new PGlite(),key=randomBytes(32);
try{
 for(const d of [source,target]){
  await d.exec("create role anon;create role authenticated;create role service_role;create schema auth;create table auth.users(id uuid primary key);create function public.recovery_rehearsal_immutable() returns trigger language plpgsql as $$begin raise exception 'immutable source';end$$;");
  await q(d,'insert into auth.users values($1),($2),($3),($4)',[u,v,cust,review]);
  for(const r of roots)await d.exec('create table '+t(r)+'(id uuid primary key,user_id uuid not null references auth.users(id));alter table '+t(r)+' enable row level security;');
  for(const [name,sql] of ordered){await d.exec(sql);await d.exec('alter table '+t(name)+' enable row level security;revoke all on '+t(name)+' from public,anon,authenticated,service_role;create trigger recovery_rehearsal_no_mutation before update or delete on '+t(name)+' for each row execute function public.recovery_rehearsal_immutable();');}
 }
 const metadata=await catalog(source);
 async function seed(d,name,owner){
  const rowId=owner===u?uid:vid,c=metadata.find(r=>r.name===name).columns,fields=[],values=[];
  for(const col of c){
   if(col.generated||col.identity)continue;
   const k=col.name;fields.push(k);
   if(k==='user_id')values.push(owner);
   else if(['custodian','intake_actor'].includes(k))values.push(cust);
   else if(['reviewer','reviewer_actor'].includes(k))values.push(review);
   else if(k==='predecessor')values.push(null);
   else if(col.type==='uuid')values.push(rowId);
   else if(col.type==='jsonb')values.push('{"number":9007199254740993.123456789,"synthetic":true}');
   else if(col.type==='text')values.push(k==='reason'?'test-only source reversal':hash(owner+name+k));
   else if(col.type.includes('timestamp'))values.push('2026-12-26T00:00:00Z');
   else if(col.type==='numeric'||col.type==='bigint'||col.type==='integer')values.push('1');
   else if(col.type==='boolean')values.push(true);
   else throw Error('Unexpected candidate type '+name+'.'+k+': '+col.type);
  }
  await q(d,'insert into '+t(name)+'('+fields.map(n).join(',')+') values('+fields.map((_,i)=>'$'+(i+1)).join(',')+')',values);
 }
 for(const name of [...roots,...ordered.map(x=>x[0])]){await seed(source,name,v);await seed(source,name,u);await seed(target,name,v);}
 const a=await captureOwnerArchive(source,u,{sourceSchemaVersion:'candidate-migration-20-actual-table-ddls-v1'});
 assert.equal(a.held.length,0);assert.equal(a.tables.length,22);for(const [name] of ordered)assert.equal(a.tables.find(x=>x.table===name).count,1);
 const sealed=sealOwnerArchive(a,{key,keyId:'synthetic-migration-proof',trustedSha:a.archive_sha256});
 const result=await recoverSealedOwnerArchiveToOfflineTarget(target,sealed.envelope,{key,receipt:sealed.receipt,expectedKeyId:'synthetic-migration-proof',expectedOwner:u,explicitConfirm:true});
 assert.equal(result.tables,22);assert.equal(result.rows,22);
 for(const [name] of ordered){assert.equal((await q(target,'select count(*)::int as count from '+t(name)))[0].count,2);}
 await target.exec('set role authenticated');await assert.rejects(q(target,'select * from recovered_global_route_exception_reviews'),/permission denied/);await target.exec('reset role');
 console.log(JSON.stringify({exact_candidate_create_table_statements:20,synthetic_parent_roots:2,owner_rows_restored:result.rows,owner_scope_complete_for_test:true,private_source_table_denied:true,provider_and_real_data_touched:false}));
}finally{key.fill(0);await source.close();await target.close();}
