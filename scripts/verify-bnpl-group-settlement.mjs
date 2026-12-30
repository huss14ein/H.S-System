import {PGlite} from '@electric-sql/pglite';import {readFileSync} from 'node:fs';import {createHash,randomUUID} from 'node:crypto';import assert from 'node:assert/strict';const root=process.cwd(),owner='00000000-0000-4000-8000-000000000001',member='00000000-0000-4000-8000-000000000002',bank=randomUUID();const actual=false,db=new PGlite();const q=(sql,p=[])=>db.query(sql,p),one=async(sql,p=[])=>Object.values((await q(sql,p)).rows[0])[0],role=async(r,u)=>{await db.exec('reset role');await q("select set_config('app.uid',$1,false)",[u]);await db.exec('set role '+r)};
try{await db.exec(`create schema auth;create role anon;create role authenticated;create role service_role;create table auth.users(id uuid primary key);insert into auth.users values('${owner}'),('${member}');create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('app.uid',true),'')::uuid $$;grant usage on schema auth to authenticated;grant execute on function auth.uid() to authenticated;create table users(id uuid primary key,role text,approved boolean,signup_rejected boolean);insert into users values('${owner}','Admin',true,false),('${member}','Member',true,false);create table liabilities(id uuid primary key,user_id uuid,name text,type text,amount numeric(18,4),status text);create table accounts(id uuid primary key,user_id uuid,name text,type text,currency text,balance numeric);create table transactions(id uuid primary key,user_id uuid,"accountId" uuid,date date,description text,amount numeric(18,4),status text,type text,category text,"transferGroupId" uuid,transfer_group_id uuid,"recurringId" uuid,recurring_id uuid,reconciliation_adjustment_id uuid);create function public.deny_exact_execution_evidence_mutation() returns trigger language plpgsql as $$begin raise exception 'Immutable evidence';end;$$;`);
await db.exec(readFileSync(root+'/supabase/migrations/20260424120000_add_installment_payments_core.sql','utf8'));await db.exec(readFileSync(root+'/supabase/test-only/recovered_imported_installment_obligations.sql','utf8'));await db.exec(readFileSync(root+'/supabase/test-only/recovered_bnpl_lifecycle.sql','utf8'));await db.exec(readFileSync(root+'/supabase/test-only/recovered_bnpl_grouped_settlements.sql','utf8'));await role('authenticated',owner);
const day=new Date().toISOString().slice(0,10);
const plans=[randomUUID(),randomUUID()], hash=x=>createHash('sha256').update(x).digest('hex');
for(const [index,p] of plans.entries()) await one('select create_bnpl_lifecycle_plan($1,$2,$3,$4,$5,$6,$7::jsonb)',[p,'TAMARA','SAR','synthetic-order-'+index,'Synthetic merchant '+index,'Shopping',JSON.stringify([{due:day,minor:index?'20001':'10002'}])]);
const get=async()=>await one('select read_my_bnpl_lifecycle()'), getGroups=async()=>await one('select read_my_bnpl_group_settlements()');
const total=async()=> (await get()).reduce((s,x)=>s+Number(x.remaining_minor),0);
const post=async(amount,desc='Tamara grouped payment',category='Installments')=>{
 await db.exec('reset role'); const id=randomUUID(); await q('insert into accounts values($1,$2,$3,$4,$5,$6) on conflict do nothing',[bank,owner,'TEST ONLY','Checking','SAR','5000.00']);
 await q('insert into transactions(id,user_id,"accountId",date,description,amount,status,type,category) values($1,$2,$3,$4,$5,$6,$7,$8,$9)',[id,owner,bank,day,desc,(amount/100).toFixed(2),'Approved',amount<0?'expense':'income',category]); await role('authenticated',owner);return id;
};
const currentMember=async (p,minor,occ)=>{const x=(await get()).find(t=>t.plan_id===p);return {plan_id:p,version:x.version,source_occurrence:occ,allocations:[{id:x.schedule[0].id,minor:String(minor)}]};};
const req=(tx,kind,amount,ref,members,prior=null)=>({kind,provider:'TAMARA',amount_minor:String(amount),financial_transaction_id:tx,event_date:day,provider_reference:ref,source_sha:hash(ref),confirmed:true,prior_group_id:prior,members});
const apply=async(id,r)=>one('select apply_bnpl_group_settlement($1,$2::jsonb)',[id,JSON.stringify(r)]);
const single=async(p,kind,amount,tx=null,caseRef=null,prior=null)=>{const x=(await get()).find(t=>t.plan_id===p);let ref=randomUUID();return one('select apply_bnpl_lifecycle_event($1,$2,$3,$4::jsonb)',[randomUUID(),p,x.version,JSON.stringify({kind,amount_minor:String(amount),event_date:day,provider_reference:ref,source_sha:hash(ref),source_occurrence:1,confirmed:true,financial_transaction_id:tx,refund_case_reference:caseRef,prior_event_id:prior,allocations:kind==='payment'?[{id:x.schedule[0].id,minor:String(amount)}]:[]})]);};
assert.equal(await total(),30003);
await assert.rejects(q('select * from public.bnpl_group_settlements'),/permission denied/);
// Atomic failure: payments cannot exceed outstanding or differ from amount; no first-member mutation.
let tx=await post(-15000),m=[await currentMember(plans[0],5000,1),await currentMember(plans[1],9000,2)];
let bad=req(tx,'payment',15000,'bad-group',m);
await assert.rejects(apply(randomUUID(),bad),/exactly equal/);assert.equal(await total(),30003);assert.equal((await getGroups()).length,0);
m[1].allocations[0].minor='10000';
let stale=structuredClone(m);stale[1].version=999;await assert.rejects(apply(randomUUID(),req(tx,'payment',15000,'stale-group',stale)),/state changed/);assert.equal(await total(),30003);
let duplicates=structuredClone(m);duplicates[1].source_occurrence=1;await assert.rejects(apply(randomUUID(),req(tx,'payment',15000,'duplicate-occurrence',duplicates)),/Duplicate source occurrence/);assert.equal(await total(),30003);
let good=req(tx,'payment',15000,'good-group',m),id=randomUUID();
assert.equal(await apply(id,good),id);assert.equal(await total(),15003);assert.equal(await apply(id,good),id);
await assert.rejects(apply(randomUUID(),good),/linked|conflicting/);assert.equal(await total(),15003);
let groups=await getGroups();assert.equal(groups.length,1);assert.equal(groups[0].members.length,2);assert.equal(groups[0].source_valid,true);
const firstEvent=(await get()).find(x=>x.plan_id===plans[0]).events[0];
await assert.rejects(single(plans[0],'noncash_reversal',5000,null,null,firstEvent.id),/grouped reversal/);
// Grouped receipt remains immutable even after settlement. The single-payment path cannot reuse it.
await db.exec('reset role');await assert.rejects(q('update transactions set amount=-1 where id=$1',[tx]),/Grouped BNPL source/);await role('authenticated',owner);
// Exact opposite bank posting reopens both obligations atomically.
const reversalTx=await post(15000,'Tamara payment reversal','Refund'),members=await Promise.all(plans.map((p,i)=>currentMember(p,1,i+1)));
const reverse=req(reversalTx,'payment_reversal',15000,'reversal-group',members,id),revId=randomUUID();
assert.equal(await apply(revId,reverse),revId);assert.equal(await total(),30003);assert.equal(await apply(revId,reverse),revId);
assert.equal((await getGroups()).find(x=>x.id===id).reversed,true);
const caseRefs=['refund-A','refund-B'];await single(plans[0],'refund_request',1000,null,caseRefs[0]);await single(plans[1],'refund_request',2000,null,caseRefs[1]);
const refundTx=await post(3000,'Tamara refund','Refund');const refundMembers=(await Promise.all(plans.map((p,i)=>currentMember(p,1,i+1)))).map((m,i)=>({...m,refund_case_reference:caseRefs[i],amount_minor:String(i?2000:1000),allocations:[]}));
const refundId=randomUUID();await apply(refundId,req(refundTx,'refund_cash',3000,'group-refund',refundMembers));assert.equal((await get()).reduce((n,p)=>n+Number(p.pending_refund_minor),0),0);
assert.equal(await total(),30003);
const refundReverseTx=await post(-3000,'Tamara cash refund reversal','Refund');let refundRevMembers=await Promise.all(plans.map((p,i)=>currentMember(p,1,i+1)));await apply(randomUUID(),req(refundReverseTx,'cash_refund_reversal',3000,'group-refund-reversal',refundRevMembers,refundId));assert.equal((await get()).reduce((n,p)=>n+Number(p.pending_refund_minor),0),3000);
const finalTx=await post(-30003),full=await Promise.all(plans.map((p,i)=>currentMember(p,i?20001:10002,i+1)));await apply(randomUUID(),req(finalTx,'payment',30003,'full-early-group',full));assert.equal(await total(),0);assert((await get()).every(p=>p.schedule[0].status==='PAID'));
// The original single-plan path still works but cannot reuse a grouped bank debit.
const solo=randomUUID();await one('select create_bnpl_lifecycle_plan($1,$2,$3,$4,$5,$6,$7::jsonb)',[solo,'TAMARA','SAR','solo-synthetic','Solo synthetic','Shopping',JSON.stringify([{due:day,minor:'15000'}])]);
await assert.rejects(single(solo,'payment',15000,tx),/grouped settlement/);assert.equal(await total(),15000);
const soloTx=await post(-15000,'Tamara individual payment');await single(solo,'payment',15000,soloTx);assert.equal(await total(),0);
await role('authenticated',member);assert.deepEqual(await getGroups(),[]);await assert.rejects(apply(randomUUID(),good),/Owner admin required/);
await db.exec('reset role');assert.equal(await one('select count(*)::int from transactions'),6);assert.equal(await one('select balance::text from accounts'),'5000.00');assert.equal(await one('select count(*)::int from ledger_entries'),0);assert.equal(await one('select sum(amount)::text from liabilities'),'0.0000');
console.log('PASS atomic grouped partial/full/early payments, refunds, reversals, exact amount, rollback, idempotency, owner isolation, immutable original postings, and zero extra bank postings');
}catch(e){console.error('ERROR',e.message,e.detail,e.where);process.exitCode=1}finally{await db.close()}
