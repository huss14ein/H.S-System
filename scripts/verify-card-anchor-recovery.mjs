import {installCardAnchorProductionGuards} from './card-anchor-production-guards.mjs';
import {PGlite} from '@electric-sql/pglite';
import {readFileSync} from 'node:fs';
import {randomUUID} from 'node:crypto';
import assert from 'node:assert/strict';
const db=new PGlite(),u=randomUUID(),other=randomUUID(),a=randomUUID(),anchor=randomUUID(),basis=randomUUID();
const q=(s,p=[])=>db.query(s,p),one=async(s,p=[])=>Object.values((await q(s,p)).rows[0])[0];
const role=async id=>{await db.exec('reset role');await q("select set_config('app.uid',$1,false)",[id]);await db.exec('set role authenticated');};
const reset=()=>db.exec('reset role');
try{
 await db.exec(`
 create role anon;create role authenticated;create role service_role;create schema auth;create schema finova_security;
 create table auth.users(id uuid primary key);create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('app.uid',true),'')::uuid$$;
 create table users(id uuid primary key,approved boolean);
 create function public.finova_job_owner(u uuid) returns boolean language sql stable security definer set search_path='' as $$select exists(select 1 from public.users where id=u and approved)$$;
 create function finova_security.assert_approved_rpc_caller() returns void language plpgsql security definer set search_path='' as $$begin if not public.finova_job_owner(auth.uid()) or current_setting('app.allowed',true)='false' then raise exception 'Approved current session required';end if;end$$;
 create table finova_security.guarded_rpc_inventory(original_signature text,original_schema text,original_name text,result_type text,input_arguments text,was_service_executable boolean);
 create table accounts(id uuid primary key,user_id uuid,type text,currency text,owner text,balance numeric);
 create table reconciliation_adjustments(id uuid primary key,user_id uuid,entity_id uuid,entity_type text,mechanism text,delta numeric,before_value numeric,actual_value numeric,status text,reversed_by_adjustment_id uuid,generated_transaction_id uuid,effective_date date,currency text);
 create table transactions(id uuid primary key default gen_random_uuid(),user_id uuid,"accountId" uuid,date date,description text,amount numeric,type text,category text,status text,note text,reconciliation_adjustment_id uuid,historical_transfer_restoration_id uuid,historical_false_transfer_reclassification_id uuid,"budgetCategory" text,budget_category text,"transferGroupId" uuid,transfer_group_id uuid,"transferRole" text,transfer_role text,"recurringId" uuid,recurring_id uuid);
 create table account_shares(account_id uuid,owner_user_id uuid,show_balance boolean);
 create table budget_shares(owner_user_id uuid,shared_with_user_id uuid,category text);
 create table budget_shared_transactions(owner_user_id uuid,contributor_user_id uuid,source_transaction_id uuid);
 create table period_locks(user_id uuid,year_month text);create table finova_fiscal_closes(user_id uuid,state text,starts_on date,ends_on date);
 create table finova_recon_source_receipts(id uuid primary key,adjustment_id uuid,transaction_id uuid,disposition text,user_id uuid,account_id uuid,source_as_of date,delta numeric);
 create table recovered_card_issuer_commits(account_id uuid);create table recovered_card_export_commits(account_id uuid);create table recovered_nonzero_card_commits(account_id uuid);create table recovered_card_merchant_reattribution_commits(card_account_id uuid);
 create function public.finova_manual_lock(u uuid) returns void language plpgsql security definer set search_path='' as $$begin lock table public.accounts,public.transactions,public.budget_shares,public.budget_shared_transactions,public.period_locks in share row exclusive mode;end$$;
 create function public.finova_manual_immutable() returns trigger language plpgsql as $$begin raise exception 'Immutable';end$$;
 `);
 for(const t of ['recovered_card_issuer_occurrences','recovered_card_export_members','recovered_card_merchant_reattribution_members','recovered_nonzero_card_occurrences','recovered_rajhi_card_peer_members','recovered_complete_bank_economic_members'])
  await db.exec('create table '+t+'(document_sha256 text,source_ordinal integer)');
 await q('insert into auth.users values($1),($2)',[u,other]);await q('insert into users values($1,true),($2,true)',[u,other]);
 await q("insert into accounts values($1,$2,'Credit','SAR',null,-740.63)",[a,u]);
 await q("insert into reconciliation_adjustments values($1,$2,$3,'account','reconcile_balance',-301.21,-300,-601.21,'applied',null,$4,'2025-12-20','SAR')",[anchor,u,a,basis]);
 await q("insert into transactions values($1,$2,$3,'2025-12-20','Historical adjustment',-301.21,'expense','Reconciliation Adjustment','Approved','reconciliation:reconcile_balance',$4)",[basis,u,a,anchor]);
 await q("insert into transactions(user_id,\"accountId\",date,description,amount,type,category,status) values($1,$2,'2025-12-21','Later purchase',-139.42,'expense','Personal','Approved')",[u,a]);
 await q("insert into account_shares values($1,$2,true)",[a,u]);await q("insert into budget_shares values($1,$2,'Groceries')",[u,other]);
 await db.exec(readFileSync('supabase/releases/20270102-card-anchor-recovery/001.sql','utf8'));
 // Install the exact guard already present in production, not a permissive mock.
 await installCardAnchorProductionGuards(db);
 await db.exec('grant insert,select,update,delete on transactions to authenticated');
 // No private production values are present in this synthetic fixture.
 const req={anchor_id:anchor,attested:true,source_sha:'d'.repeat(64),source_ref:'Synthetic issuer source',statement_due:'600.00',reserved:'140.63',rows:[{ordinal:1,date:'2025-12-03',posted:'2025-12-05',merchant:'Synthetic Shop A',amount:'42.31'},{ordinal:2,date:'2025-12-10',posted:'2025-12-12',merchant:'Synthetic Shop B',amount:'99.09'},{ordinal:3,date:'2025-12-03',posted:'2025-12-05',merchant:'Synthetic Shop A',amount:'42.31'}]};
 const preview=r=>one('select public.preview_my_card_anchor_recovery($1::jsonb)',[JSON.stringify(r)]);
 const apply=(id,r,d)=>one('select public.apply_my_card_anchor_recovery($1,$2::jsonb,$3)',[id,JSON.stringify(r),d]);
 await role(other);await assert.rejects(preview(req),/Eligible unlinked/);await role(u);
 await q("select set_config('app.allowed','false',false)");await assert.rejects(preview(req),/Approved current session/);await q("select set_config('app.allowed','true',false)");
 const p=await preview(req);assert.equal(p.total,'183.71');assert.equal(p.residual,'-117.5');assert.equal(p.balance_change,'0');
 await assert.rejects(preview({...req,reserved:'140.64'}),/issuer exposure/);
 await assert.rejects(preview({...req,rows:[req.rows[0],req.rows[0]]}),/Distinct/);
 await assert.rejects(preview({...req,rows:[{...req.rows[0],posted:'2025-12-20'}]}),/pre-anchor/);
 await assert.rejects(preview({...req,rows:[{...req.rows[0],amount:'500'}]}),/anchor residual/);
 await reset();await q("insert into period_locks values($1,'2025-12')",[u]);await role(u);await assert.rejects(preview(req),/locked/);
 await reset();await q('delete from period_locks');await q('insert into recovered_card_issuer_commits values($1)',[a]);await role(u);await assert.rejects(preview(req),/reviewed issuer/);
 await reset();await q('delete from recovered_card_issuer_commits');await q("insert into transactions(user_id,\"accountId\",date,description,amount,type,category,status) values($1,$2,'2025-12-04','Possible duplicate',-42.31,'expense','Personal','Approved')",[u,a]);await role(u);await assert.rejects(preview(req),/Existing amount/);
 await reset();await q("delete from transactions where description='Possible duplicate'");await role(u);
 await assert.rejects(apply(randomUUID(),req,'wrong'),/preimage changed/);
 // Reproduce deployed PR's production failure with its real protection, and prove rollback.
 await assert.rejects(apply(randomUUID(),req,p.digest),/Exact independently reviewed reconciliation receipt required/);
 await reset();assert.equal(await one('select count(*)::int from finova_card_anchor_reviews'),0);assert.equal(await one('select count(*)::int from finova_card_anchor_members'),0);assert.equal(await one('select count(*)::int from transactions'),2);
 await db.exec(readFileSync('supabase/releases/20270102-card-anchor-recovery/002.sql','utf8'));
 // Original guard remains active: unreviewed positive plug and forged basis labels both fail.
 const ordinary=`insert into transactions(user_id,"accountId",date,description,amount,type,category,status,note) values($1,$2,'2025-12-20','Historical card anchor basis (not an issuer credit)',183.71,'income','Reconciliation Adjustment','Approved',$3)`;
 await assert.rejects(q(ordinary,[u,a,'reconciliation:historical_card_basis:'+anchor]),/Exact independently reviewed reconciliation receipt required/);
 await role(u);await assert.rejects(q(ordinary,[u,a,'reconciliation:historical_card_basis:'+anchor]),/cannot be directly mutated/);
 await assert.rejects(q('insert into finova_card_anchor_basis_intents values($1,$2)',[randomUUID(),randomUUID()]),/permission denied/);
 // A different source authority cannot be overridden by this compatibility path.
 await reset();const authoritativeReport=randomUUID();
 await q('insert into source_native_recovery_reports values($1,$2,$3)',[authoritativeReport,u,a]);
 await q('insert into source_wallet_cache_applied values($1,$2)',[authoritativeReport,u]);
 await role(u);await assert.rejects(apply(randomUUID(),req,p.digest),/Source-native wallet authority requires independently reviewed continuation/);
 await reset();await q('delete from source_wallet_cache_applied');await q('delete from source_native_recovery_reports');await role(u);
 // Production-style fault injection in synthetic DB only: an altered positive
 // basis must never commit, nor leave its intent or negative member rows behind.
 await reset();
 await db.exec(`create function public.test_bad_card_basis() returns trigger language plpgsql as $$begin if new.note like 'reconciliation:historical_card_basis:%' then new.amount:=new.amount+0.01;end if;return new;end$$;create trigger aaa_test_bad_card_basis before insert on public.transactions for each row execute function public.test_bad_card_basis();`);
 await role(u);await assert.rejects(apply(randomUUID(),req,p.digest),/Historical card basis differs from exact reviewed intent/);
 await reset();assert.equal(await one('select count(*)::int from finova_card_anchor_reviews'),0);assert.equal(await one('select count(*)::int from finova_card_anchor_members'),0);assert.equal(await one('select count(*)::int from finova_card_anchor_basis_intents'),0);assert.equal(await one('select count(*)::int from transactions'),2);
 await db.exec('drop trigger aaa_test_bad_card_basis on public.transactions;drop function public.test_bad_card_basis()');await role(u);
 const id=randomUUID(),result=await apply(id,req,p.digest);assert.equal(result.review_id,id);
 const audit=await one('select public.read_my_card_anchor_recovery()');assert.equal(audit.length,1);assert.equal(audit[0].rows.length,4);assert.equal(audit[0].rows.filter(x=>x.kind==='issuer_debit'&&x.source.amount==='42.31').length,2);assert.ok(audit[0].rows.every(x=>x.current_match));
 assert.equal((await apply(id,req,p.digest)).idempotent,true);await assert.rejects(preview(req),/Existing amount/);
 await reset();assert.equal(await one('select balance::text from accounts where id=$1',[a]),'-740.63');assert.equal(await one('select sum(t.amount)::text from transactions t join finova_card_anchor_members m on m.transaction_id=t.id'),'0.00');
 assert.equal(await one('select delta::text from reconciliation_adjustments where id=$1',[anchor]),'-301.21');
 assert.equal(await one('select count(*)::int from finova_card_anchor_basis_intents'),1);
 // An existing exact independent receipt continues to authorize its separate reserved adjustment.
 const independentlyReviewed=randomUUID(),independentAdjustment=randomUUID();
 await q("insert into finova_recon_source_receipts values($1,$2,$3,'posted_correction',$4,$5,'2025-12-22',1.11)",[randomUUID(),independentAdjustment,independentlyReviewed,u,a]);
 await q(`insert into transactions(id,user_id,"accountId",date,description,amount,type,category,status,reconciliation_adjustment_id) values($1,$2,$3,'2025-12-22','Synthetic independent review',1.11,'income','Reconciliation Adjustment','Approved',$4)`,[independentlyReviewed,u,a,independentAdjustment]);
 await assert.rejects(q('update transactions set amount=9 where id=$1',[independentlyReviewed]),/Reviewed correction transaction is immutable/);
 await assert.rejects(q(ordinary,[u,a,'reconciliation:historical_card_basis:'+anchor]),/Exact independently reviewed reconciliation receipt required/);
 await assert.rejects(q('update finova_card_anchor_basis_intents set transaction_id=$1',[randomUUID()]),/Immutable/);
 // Deferred completeness rejects a dangling intent even if inserted by privileged test harness.
 await assert.rejects(q('insert into finova_card_anchor_basis_intents values($1,$2)',[id,randomUUID()]),/duplicate key/);
 await assert.rejects(q("update reconciliation_adjustments set status='reversed' where id=$1",[anchor]),/Immutable reviewed/);
 await assert.rejects(q("delete from transactions where description='Synthetic Shop A'"),/Immutable reviewed/);
 await assert.rejects(q('update transactions set amount=-1 where id=$1',[basis]),/Immutable reviewed/);
 await assert.rejects(q("insert into transactions(user_id,\"accountId\",date,description,amount,type,category,status) values($1,$2,'2025-12-04','Resent SMS',-42.31,'expense','Personal','Approved')",[u,a]),/Possible replay/);
 const unrelated=randomUUID(),rejected=randomUUID();
 await q("insert into transactions(id,user_id,\"accountId\",date,description,amount,type,category,status) values($1,$2,$3,'2025-12-04','Unrelated expense',-1.23,'expense','Personal','Approved'),($4,$2,$3,'2025-12-03','Rejected historical candidate',-42.31,'expense','Personal','Rejected')",[unrelated,u,a,rejected]);
 await assert.rejects(q("update transactions set amount=-42.31 where id=$1",[unrelated]),/Possible replay/);
 await assert.rejects(q("update transactions set status='Approved' where id=$1",[rejected]),/Possible replay/);
 await q("update transactions set description='Unrelated expense corrected' where id=$1",[unrelated]);
 assert.equal(await one("select amount::text from transactions where id=$1",[unrelated]),'-1.23');
 assert.equal(await one("select status from transactions where id=$1",[rejected]),'Rejected');
 await q("delete from transactions where id in ($1,$2)",[unrelated,rejected]);

 assert.equal(await one("select has_table_privilege('authenticated','public.finova_card_anchor_members','SELECT')"),false);
 assert.equal(await one("select has_function_privilege('authenticated','finova_security.apply_card_anchor_recovery(uuid,jsonb,text)','EXECUTE')"),false);
 console.log('PASS exact anchored historical card source recovery, immutable audit, zero net, original anchor preserved, replay and access checks');
}catch(e){console.error(e);process.exitCode=1}finally{await db.close()}
