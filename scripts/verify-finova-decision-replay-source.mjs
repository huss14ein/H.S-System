import {PGlite} from '@electric-sql/pglite';import {randomUUID as id,createHash} from 'node:crypto';import {readFileSync,writeFileSync} from 'node:fs';import assert from 'node:assert/strict';
const D=process.argv[2],db=new PGlite(D+'/db'),proof=JSON.parse(readFileSync(D+'/decision-source-proof.json')),q=(s,p=[])=>db.query(s,p).then(r=>r.rows),v=async(s,p=[])=>Object.values((await q(s,p))[0])[0],e=s=>db.exec(s),sha=b=>createHash('sha256').update(b).digest('hex'),cust=id(),reviewer=id(),{owner,member}=proof;
const role=async(a,r='authenticated')=>{await e('reset role');await q("select set_config('app.uid',$1,false),set_config('request.jwt.claim.sub',$1,false)",[a]);await e('set role '+r)};
try{
await e('reset role');await q("insert into auth.users(id,email) values($1,$3),($2,$3)",[cust,reviewer,'synthetic-replay@localhost.invalid']);await e(readFileSync('supabase/test-only/finova_decision_replay_sources.sql','utf8'));
const s=proof.sourceRows.find(x=>x.id===proof.historicalId).manifest,docs=['coverage','cash','prices','fees','fx','concentration'].map(x=>Buffer.from('synthetic replay coverage '+x)),hashes=docs.map(sha),ref=(i,ordinal=1)=>({document_sha:hashes[i],page:1,ordinal}),base=Date.parse(s.quote.source_at),iso=i=>new Date(base+i*3600000).toISOString().replace(/\.\d{3}Z/,'Z');
const points=['8','8','13','13'].map((price,i)=>({ ...ref(2,i+1),sequence:i+1,at:iso(i+1),observed_at:iso(i+1),price,currency:'USD',session:'regular',fee:i<2?'0.50':'1',tax:i<2?'0.10':'0',fee_source:{...ref(3,i+1),as_of:iso(i+1)},fx:'3.76',fx_source:{...ref(4,i+1),as_of:iso(i+1)},other_equities:'880',concentration_source:{...ref(5,i+1),as_of:iso(i+1),complete_native_equities:true}}));
const m={documents:hashes.map(sha=>({sha})),security_id:s.security_id,currency:s.currency,coverage:'complete_reviewed_sample_schedule',corporate_action_coverage:'reviewed_no_actions_in_interval',coverage_source:ref(0),opening_cash_source:ref(1),opening_at:s.quote.source_at,end_at:iso(4),opening_cash:'100',expected_sample_times:points.map(p=>p.at),points};
const before=await v('select finova_ca_state($1,$2,$3,$4)',[owner,proof.pf,proof.account,proof.symbol]);
const retain=async(z=m,bytes=docs,rid=id())=>{await role(cust,'finova_source_custodian');return {id:rid,dig:await v('select retain_finova_decision_replay($1,$2,$3::jsonb,$4::bytea[])',[rid,proof.historicalId,JSON.stringify(z),bytes])}};
const confirm=async(r,a=reviewer)=>{await role(a,'finova_source_reviewer');return q('select confirm_finova_decision_replay($1,$2,$3::bytea[])',[r.id,r.dig,docs])};
const read=async(a=owner)=>{await role(a);return v('select read_my_finova_decision_replays()')};
await assert.rejects(read(member),/Approved owner/);
await assert.rejects(retain({...m,corporate_action_coverage:'missing'}),/Complete reviewed series/);
await assert.rejects(retain({...m,points:[points[1],...points.slice(1)]}),/Unique ordered/);
await assert.rejects(retain({...m,points:[{...points[0],observed_at:iso(3)},...points.slice(1)]}),/Unique ordered/);
await assert.rejects(retain({...m,points:[{...points[0],fx_source:{...points[0].fx_source,as_of:iso(2)}},...points.slice(1)]}),/FX reference/);
await assert.rejects(retain(m,[Buffer.from('bad'),...docs.slice(1)]),/custody/);
const a=await retain();assert.equal((await read()).length,0);await assert.rejects(confirm(a,cust),/Independent same-byte/);await confirm(a);assert.equal((await read())[0].id,a.id);
await e('reset role');await assert.rejects(q("update finova_decision_replay_reviews set manifest='{}' where id=$1",[a.id]),/immutable/i);
assert.deepEqual(await v('select finova_ca_state($1,$2,$3,$4)',[owner,proof.pf,proof.account,proof.symbol]),before);
writeFileSync(D+'/decision-replay-proof.json',JSON.stringify({id:a.id,sourceId:proof.historicalId,syntheticOnly:true,financialUnchanged:true}));console.log('PASS reviewed immutable complete source sample custody, chronological/no-lookahead, held corporate action, FX, owner/member, no financial change');
}catch(err){console.error(err.message,err.where,err.internalQuery);process.exitCode=1}finally{await e('rollback;reset role');await db.close()}
