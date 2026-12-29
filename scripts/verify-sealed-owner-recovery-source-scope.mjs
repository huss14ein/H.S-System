// TEST ONLY. Source-derived table names, owner/FK/generated shape; synthetic data only.
// Does not reproduce all live columns, triggers, RLS or provider-managed schemas.
import {PGlite} from '@electric-sql/pglite';
import assert from 'node:assert/strict';
import {readFileSync,writeFileSync} from 'node:fs';
import {randomBytes,createHash} from 'node:crypto';
import {captureOwnerArchive} from './backup/owner-recovery.mjs';
import {sealOwnerArchive,openOwnerArchive,recoverSealedOwnerArchiveToOfflineTarget} from './backup/sealed-owner-archive.mjs';
const [shapePath,proofPath]=process.argv.slice(2);
const src=JSON.parse(readFileSync(shapePath,'utf8')),u='00000000-0000-4000-8000-000000000001',v='00000000-0000-4000-8000-000000000002',uid='00000000-0000-4000-8000-000000000011',vid='00000000-0000-4000-8000-000000000012',money='9007199254740993.123456789123',q=(d,s,p=[])=>d.query(s,p).then(x=>x.rows),one=async(d,s,p=[])=>Object.values((await q(d,s,p))[0])[0],n=x=>'"'+x.replaceAll('"','""')+'"',t=x=>'public.'+n(x),sha=x=>createHash('sha256').update(x).digest('hex');
assert.equal(src.length,107);assert(src.every(r=>r.rls));
const remaining=new Map(src.map(r=>[r.table_name,r])),ordered=[];
while(remaining.size){let advanced=false;for(const [name,r] of remaining){if(r.foreign_keys.some(f=>f.parent_schema==='public'&&f.parent!==name&&remaining.has(f.parent)))continue;ordered.push(r);remaining.delete(name);advanced=true;}assert(advanced,'Source table dependency cycle');}
const held=new Set(['users','categories','permissions','account_shares','budget_shares','budget_shared_transactions']);
const cols=new Map(src.map(r=>[r.table_name,new Map([['id',r.table_name==='kpi_reconciliation_diagnostics'?'bigint generated always as identity':'uuid'],...(r.has_owner?[['user_id','uuid']]:[]),['exact_amount','numeric'],['metadata','jsonb']])]));
for(const r of src)for(const f of r.foreign_keys)f.cols.forEach((c,i)=>{const typ=f.parent_cols[i]==='source_hash'?'text':'uuid';cols.get(r.table_name).set(c,typ);if(f.parent_schema==='public'&&f.parent_cols[i]!=='id')cols.get(f.parent).set(f.parent_cols[i],typ);});
for(const c of ['equities_value','broker_cash','gross_deposits','gross_withdrawals'])cols.get('broker_statement_snapshots').set(c,'numeric');
const generated=[
 ['total_value','numeric generated always as (equities_value+broker_cash) stored'],
 ['net_capital','numeric generated always as (gross_deposits-gross_withdrawals) stored'],
 ['gain_loss','numeric generated always as (equities_value+broker_cash-gross_deposits+gross_withdrawals) stored'],
 ['roi_percent','numeric generated always as (case when gross_deposits>gross_withdrawals then round((equities_value+broker_cash-gross_deposits+gross_withdrawals)*100/(gross_deposits-gross_withdrawals),2) else null::numeric end) stored']
];
for(const [c,typ] of generated)cols.get('broker_statement_snapshots').set(c,typ);
const assetPath=u+'/'+uid+'/original.pdf',otherPath=v+'/'+vid+'/private.pdf',orphan=u+'/'+uid+'/orphan.pdf';
for(const c of ['storage_bucket','storage_path'])cols.get('financial_statements').set(c,'text');
const source=new PGlite(),target=new PGlite(),late=new PGlite();
const key=randomBytes(32),wrongKey=randomBytes(32),keyId='synthetic-key-rotation-1';
try{
 for(const d of [source,target,late]){
  await d.exec("create role authenticated;create schema auth;create table auth.users(id uuid primary key);create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('app.uid',true),'')::uuid$$;grant usage on schema auth to authenticated;grant execute on function auth.uid() to authenticated;");
  await q(d,'insert into auth.users values($1),($2)',[u,v]);
  for(const r of src){
   const c=cols.get(r.table_name);await d.exec('create table '+t(r.table_name)+'('+[...c].map(([k,typ])=>n(k)+' '+typ+(k==='id'?' primary key':'')).join(',')+');alter table '+t(r.table_name)+' enable row level security;');
   if(r.has_owner&&!held.has(r.table_name)){await d.exec('grant select on '+t(r.table_name)+' to authenticated;create policy owner_select on '+t(r.table_name)+' for select to authenticated using(user_id=auth.uid());');}
  }
  for(const [table,colMap] of cols)if(colMap.has('batch_id')&&colMap.has('source_hash'))await d.exec('alter table '+t(table)+' add unique(batch_id,source_hash)');
  for(const r of src)for(const [i,f] of r.foreign_keys.entries())await d.exec('alter table '+t(r.table_name)+' add constraint '+n('fk_'+i)+' foreign key('+f.cols.map(n).join(',')+') references '+n(f.parent_schema)+'.'+n(f.parent)+'('+f.parent_cols.map(n).join(',')+')');
 }
 async function seed(d,r,owner){
  const id=owner===u?uid:vid,all=cols.get(r.table_name),keys=[],vals=[];
  for(const [c,typ] of all){
   if(typ.includes('generated always'))continue;
   keys.push(c);
   const f=r.foreign_keys.find(f=>f.cols.includes(c));
   if(c==='user_id'||f?.parent_schema==='auth')vals.push(owner);
   else if(typ==='uuid')vals.push(id);
   else if(c==='source_hash')vals.push(owner===u?'owner-hash':'other-hash');
   else if(c==='storage_bucket')vals.push('financial-statements');
   else if(c==='storage_path')vals.push(owner===u?assetPath:otherPath);
   else if(c==='metadata')vals.push(JSON.stringify({synthetic:owner===u?'owner-test-only':'other-private-test-only'}));
   else if(typ==='numeric')vals.push(c==='gross_withdrawals'?'1.01':money);
   else throw Error('Unexpected synthetic type '+typ);
  }
  await q(d,'insert into '+t(r.table_name)+'('+keys.map(n).join(',')+') values('+keys.map((_,i)=>'$'+(i+1)).join(',')+')',vals);
 }
 for(const r of ordered){
  for(const d of [source,target,late])await seed(d,r,v);
  await seed(source,r,u);
  if(['categories','users'].includes(r.table_name))for(const d of [target,late])await seed(d,r,u);
 }
 const assetOptions={sourceSchemaVersion:'source-derived-107-table-shapes-v1',assetInventory:[{bucket:'financial-statements',path:assetPath},{bucket:'financial-statements',path:orphan}],assetBytes:new Map([['financial-statements/'+assetPath,Buffer.from('exact synthetic PDF bytes')],['financial-statements/'+orphan,Buffer.from('synthetic orphan bytes')]])};
 const archive=await captureOwnerArchive(source,u,assetOptions);
 assert.equal(archive.schema.length,107);assert.equal(archive.source_bytes_verified,true);assert(!JSON.stringify(archive.tables).includes('other-private-test-only'));
 assert(archive.tables.find(r=>r.table==='broker_statement_snapshots').rows_text.includes('total_value'));
 assert(archive.tables.some(r=>r.table==='kpi_reconciliation_diagnostics'));
 const oneSeal=sealOwnerArchive(archive,{key,keyId,trustedSha:archive.archive_sha256}),twoSeal=sealOwnerArchive(archive,{key,keyId,trustedSha:archive.archive_sha256});
 assert.notEqual(oneSeal.envelope.nonce,twoSeal.envelope.nonce);assert(!JSON.stringify(oneSeal.envelope).includes(u));assert(!JSON.stringify(oneSeal.envelope).includes(money));
 const opts={key,receipt:oneSeal.receipt,expectedKeyId:keyId,expectedOwner:u,explicitConfirm:true};
 assert.equal(openOwnerArchive(oneSeal.envelope,opts).archive_sha256,archive.archive_sha256);
 assert.throws(()=>openOwnerArchive(oneSeal.envelope,{...opts,key:wrongKey}),/authentication failed/);
 assert.throws(()=>openOwnerArchive(oneSeal.envelope,{...opts,expectedOwner:v}),/different owner/);
 const altered=structuredClone(oneSeal.envelope);altered.auth_tag=Buffer.alloc(16,9).toString('base64');
 assert.throws(()=>openOwnerArchive(altered,opts),/changed/);
 // Even if the ciphertext digest were independently replaced, AEAD still rejects manipulation.
 assert.throws(()=>openOwnerArchive(altered,{...opts,receipt:{...opts.receipt,ciphertext_sha256:sha(Buffer.from(JSON.stringify(altered)))}}),/authentication failed/);
 await late.exec("create schema finova_recovery_stage;create table finova_recovery_stage.objects(owner uuid,bucket text,path text,bytes bytea,sha256 text,primary key(bucket,path),check(path not like '%orphan.pdf'));");
 await assert.rejects(()=>recoverSealedOwnerArchiveToOfflineTarget(late,oneSeal.envelope,opts),/check constraint/);
 assert.equal(await one(late,'select count(*)::int from accounts where user_id=$1',[u]),0);
 assert.equal(await one(late,'select count(*)::int from finova_recovery_stage.objects'),0);
 assert.equal(await one(late,"select nextval(pg_get_serial_sequence('public.kpi_reconciliation_diagnostics','id'))::text"),'2');
 const result=await recoverSealedOwnerArchiveToOfflineTarget(target,oneSeal.envelope,opts);
 assert.equal(result.assets_staged_offline,2);assert.equal(result.external_storage_restored,false);
 assert.equal(await one(target,'select exact_amount::text from accounts where user_id=$1',[u]),money);
 assert.equal(await one(target,'select total_value::text from broker_statement_snapshots where user_id=$1',[u]),await one(source,'select total_value::text from broker_statement_snapshots where user_id=$1',[u]));
 assert.equal(await one(target,'select count(*)::int from accounts where user_id=$1',[v]),1);
 assert.equal(await one(target,'select id::text from kpi_reconciliation_diagnostics where user_id=$1',[u]),'2');
 assert.equal(await one(target,"select nextval(pg_get_serial_sequence('public.kpi_reconciliation_diagnostics','id'))::text"),'3');
 await assert.rejects(()=>recoverSealedOwnerArchiveToOfflineTarget(target,oneSeal.envelope,opts),/Target already contains/);
 await target.exec('set role authenticated');await q(target,"select set_config('app.uid',$1,false)",[u]);await assert.rejects(q(target,'select * from finova_recovery_stage.objects'),/permission denied/);assert.equal((await q(target,'select * from accounts')).length,1);await target.exec('reset role');
 // Composite FK referencing the other user's real synthetic parent must not be exported.
 await q(source,"insert into verified_native_nontrade_facts(id,user_id,exact_amount,metadata,account_id,batch_id,portfolio_id,source_hash) values(gen_random_uuid(),$1,1,'{}',$2,$2,$2,'other-hash-2')",[v,vid]);
 await q(source,"update verified_native_dividend_basis_resolutions set batch_id=$1,source_hash='other-hash-2' where user_id=$2",[vid,u]);
 const cross=await captureOwnerArchive(source,u,assetOptions);
 assert(cross.held.some(r=>r.table==='verified_native_dividend_basis_resolutions'&&r.reason.includes('cross-owner')));
 assert(!cross.tables.some(r=>r.table==='verified_native_dividend_basis_resolutions'));
 await q(source,'update payment_events set plan_id=null where id=$1',[uid]);
 const orphanReview=await captureOwnerArchive(source,u,assetOptions);
 assert(orphanReview.held.some(r=>r.table==='payment_events'&&r.reason.includes('missing primary owner anchor')));
 assert(!orphanReview.tables.some(r=>r.table==='payment_events'));

 const report={source_derived_table_count:107,source_table_shape_only:true,all_data_synthetic:true,verified_owner_tables:result.tables,verified_owner_rows:result.rows,held:archive.held,storage_staged_offline:result.assets_staged_offline,checks:{exact_generated_values:true,identity_exact_replay_and_transactional_sequence_advance:true,composite_cross_owner_rejected:true,ambiguous_owner_child_held:true,encrypted_archive_authenticated:true,wrong_key_and_owner_rejected:true,tamper_refused:true,late_storage_failure_rolls_back_rows_and_bytes:true,duplicate_and_overwrite_denied:true,private_stage_blocked:true},external_activation:false,production_touched:false};
 console.log(JSON.stringify(report,null,2));if(proofPath)writeFileSync(proofPath,JSON.stringify(report,null,2));
}finally{key.fill(0);wrongKey.fill(0);for(const d of [source,target,late])await d.close();}
