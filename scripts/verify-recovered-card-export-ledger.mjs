// TEST ONLY. Private source packet and previously committed independent joint peer
// fixture are externally provided. No owner financial records are embedded.
import {PGlite} from '@electric-sql/pglite';
import assert from 'node:assert/strict';
import {readFileSync,writeFileSync} from 'node:fs';
import {join} from 'node:path';
import {randomUUID} from 'node:crypto';
const [dir,dbdir]=process.argv.slice(2);if(!dir||!dbdir)throw Error('Private source directory and isolated joint DB copy required');
const read=n=>JSON.parse(readFileSync(join(dir,n),'utf8'));
const p=read('infinity-card-export-plan-private.json'),snapshot=read('infinity-full-live-snapshot.json')[0].payload,owner=p.account_before.user_id,review=randomUUID();
const db=new PGlite(dbdir),q=async(s,a=[])=>(await db.query(s,a)).rows,reset=()=>db.exec('reset role');
const role=async(id,r='authenticated')=>{await reset();await q("select set_config('app.uid',$1,false),set_config('request.jwt.claim.sub',$1,false)",[id]);await db.exec('set role '+r)};
const insert=(table,obj)=>q('insert into public.'+table+' select * from jsonb_populate_record(null::public.'+table+',$1::jsonb) on conflict do nothing',[JSON.stringify(obj)]);
try{
 // Supplement the closed independent peer fixture only with the original
 // source-authorized nonpeer book population/audit. No fabricated ledger row.
 for(const a of snapshot.adjustments)await insert('reconciliation_adjustments',a);
 for(const t of snapshot.rows.filter(x=>x.accountId===p.account_id&&x.category!=='Transfer'))await insert('transactions',t);
 const current=(await q('select to_jsonb(a) a from accounts a where id=$1',[p.account_id]))[0].a;assert.deepEqual(current,p.account_before);
 for(const x of [...p.groups.filter(g=>g.existing),...p.legacy])assert.deepEqual((await q('select to_jsonb(t) t from transactions t where id=$1',[x.transaction_id]))[0].t,x.prior_book);
 if(!(await q("select to_regclass('public.recovered_card_issuer_reviews') t"))[0].t)await db.exec(readFileSync(new URL('../supabase/test-only/recovered_credit_card_issuer_ledger.sql',import.meta.url),'utf8'));
 await db.exec(readFileSync(new URL('../supabase/test-only/recovered_credit_card_export_ledger.sql',import.meta.url),'utf8'));
 const check=(await q('select public.recovered_card_export_math($1::jsonb) r',[JSON.stringify(p)]))[0].r;
 const peers=(await q('select public.recovered_card_export_peer_read($1,$2,$3::jsonb) r',[owner,p.account_id,JSON.stringify(p)]))[0].r;assert.equal(peers.length,check.peer_payment_groups+check.peer_transfer_out_groups);
 const actors=(await q('select r.intake_actor,c.reviewer_actor from recovered_rajhi_card_peer_reviews r join recovered_rajhi_card_peer_confirmations c on c.review_id=r.id limit 1'))[0],{intake_actor:cust,reviewer_actor:reviewer}=actors;
 const member=(await q("select id from users where lower(role)='restricted' limit 1"))[0].id;
 const original=()=>q('select public.recovered_bank_scope_snapshot($1) r',[owner]).then(x=>x[0].r);
 const memberBudget=async()=>{await role(member);const z=[];for(let m=1;m<=12;m++)z.push(await q('select category,consumed_amount::text amount from public.get_shared_budget_consumed_for_me($1,$2,null,null) order by category',[Number(p.issuer_cutoff.slice(0,4)),m]));await reset();return z};
 const sharedBefore=await memberBudget(),prior=await original();
 const docs=JSON.stringify([1,2].map(n=>readFileSync(join(dir,'owner-evidence-'+n+'.json')).toString('base64')));
 const issuer=readFileSync(join(dir,'CreditTransaction2026-01-01to2026-12-19(1).pdf')),bank=readFileSync(join(dir,'PDF document.pdf'));
 const ret='select public.retain_recovered_card_export($1,$2,$3::jsonb,$4,$5,array(select decode(value,$$base64$$) from jsonb_array_elements_text($6::jsonb))) d',confirm='select public.confirm_recovered_card_export($1,$2,$3,$4,array(select decode(value,$$base64$$) from jsonb_array_elements_text($5::jsonb)))',apply='select public.apply_recovered_card_export($1,$2) r';
 await role(cust,'finova_source_custodian');await assert.rejects(q(ret,[review,owner,JSON.stringify(p),Buffer.from('wrong'),bank,docs]),/Original issuer/);const digest=(await q(ret,[review,owner,JSON.stringify(p),issuer,bank,docs]))[0].d;
 await assert.rejects(q(confirm,[review,digest,issuer,bank,docs]),/permission denied/);await role(reviewer,'finova_source_reviewer');await q(confirm,[review,digest,issuer,bank,docs]);await reset();
 await db.exec('begin');await q('update accounts set balance=1 where id=$1',[p.account_id]);await role(owner);await assert.rejects(q(apply,[review,digest]),/anchor|preimage/);await db.exec('rollback;reset role');assert.deepEqual(await original(),prior);
 await db.exec("create function local_fault_export() returns trigger language plpgsql as $$begin if (select count(*) from public.recovered_card_export_members where review_id=new.review_id)>=50 then raise exception 'forced late export rollback';end if;return new;end$$;create trigger local_fault_export before insert on recovered_card_export_members for each row execute function local_fault_export()");
 await role(owner);await assert.rejects(q(apply,[review,digest]),/forced late export rollback/);await reset();assert.deepEqual(await original(),prior);await db.exec('drop trigger local_fault_export on recovered_card_export_members');
 await role(owner);const a=(await q(apply,[review,digest]))[0].r;assert.equal(a.status,'complete_source_card_economic_ledger');for(const key of Object.keys(check))assert.deepEqual(a[key],check[key],key);
 assert.equal((await q(apply,[review,digest]))[0].r.idempotent,true);
 assert.equal((await q('select public.read_my_recovered_card_issuer_ledger($1) r',[p.account_id]))[0].r.status,a.status);
 assert.equal((await q('select public.read_my_recovered_card_issuer_ledgers() r'))[0].r.filter(x=>x.account_id===p.account_id).length,1);
 await reset();
 const after=await original();assert.deepEqual(after.accounts,prior.accounts);assert.deepEqual(after.bank.filter(x=>x.accountId!==p.account_id),prior.bank.filter(x=>x.accountId!==p.account_id));for(const k of Object.keys(prior).filter(k=>!['accounts','bank'].includes(k)))assert.deepEqual(after[k],prior[k],k);
 assert.deepEqual(await memberBudget(),sharedBefore);
 const obs=p.legacy.filter(l=>['historical_non_cash_basis','prior_adjustment_observation'].includes(l.reason));assert.equal(a.excluded_observation_ids.length,obs.length);for(const l of obs)assert.deepEqual((await q('select to_jsonb(t) t from transactions t where id=$1',[l.transaction_id]))[0].t,l.prior_book);
 const econ=(await q("select count(*)::int n,sum(amount)::text as val from transactions where \"accountId\"=$1 and status='Approved' and not(id=any($2::uuid[]))",[p.account_id,a.excluded_observation_ids]))[0];assert.equal(econ.n,check.canonical_groups);assert.equal((await q('select $1::numeric*100=$2::numeric exact',[econ.val,check.approved_ledger_net_minor]))[0].exact,true);
 await assert.rejects(q('update transactions set amount=amount+1 where id=$1',[p.groups[0].transaction_id]),/independently audited successor/);
 await role(member);await assert.rejects(q('select public.read_my_recovered_card_issuer_ledger($1)',[p.account_id]),/Owner-only/);await reset();
 writeFileSync(join(dir,'infinity-canonical-actual-proof.json'),JSON.stringify({result:{...a,source_rows:undefined,post_rows:undefined,post_payment_rows:undefined},owner,member,review,sourceCustody:true,independentReview:true,staleRejected:true,lateRollback:true,memberDenied:true,noCurrentBalanceChanged:true,peerBankUnchanged:true,memberBudgetUnchanged:true,immutablePriorObservations:true},null,2));console.log('ACTUAL EXPORT PASS',JSON.stringify({...a,source_rows:undefined,post_rows:undefined,post_payment_rows:undefined}));
}catch(e){console.error('EXPORT FAIL',e.message,e.where,e.detail);process.exitCode=1}finally{await db.close()}
