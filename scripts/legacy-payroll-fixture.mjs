import {readFileSync} from 'node:fs';
import {randomUUID} from 'node:crypto';
import assert from 'node:assert/strict';
export async function installLegacyPayrollFixture(db,u,m,a){
 const q=(s,p=[])=>db.query(s,p),one=async(s,p=[])=>Object.values((await q(s,p)).rows[0])[0];
 const extract=(path,schema,name)=>{const x=readFileSync(path,'utf8').match(new RegExp('create (?:or replace )?function '+schema+'\\.'+name+'\\([\\s\\S]*?\\$\\$;','i'));assert.ok(x,name);return x[0].replace(/^create function/i,'create or replace function')};
 const base='supabase/releases/20261229/001-033.sql',sec='supabase/releases/20261229/116-118.sql';
 await db.exec(`alter table transactions add column if not exists category_id uuid;
 alter table transactions alter column amount type numeric(24,6);
 create schema finova_security;revoke all on schema finova_security from public,anon,authenticated,service_role;
 create table finova_security.guarded_rpc_inventory(original_signature text primary key,original_schema text,original_name text,result_type text,input_arguments text,was_service_executable boolean,protected_at timestamptz default now());
 create function auth.jwt() returns jsonb language sql stable as $$select jsonb_build_object('role','authenticated','aal','aal1')$$;
 create table auth.mfa_factors(user_id uuid,status text);
 create function public.finova_session_identity_allowed() returns boolean language sql stable as $$select auth.uid() is not null and coalesce(current_setting('app.session_allowed',true),'true')='true'$$;
 create table recovered_bank_scope_commits(user_id uuid,account_id uuid);
 create table recovered_complete_bank_economic_commits(user_id uuid,account_id uuid);
 create table recovered_native_bank_statement_commits(user_id uuid,account_id uuid);
 create table recovered_native_bank_payroll_commits(user_id uuid,account_id uuid);
 `);
 for(const [path,schema,name] of [[base,'public','finova_job_owner'],[base,'public','finova_manual_lock'],[base,'public','finova_manual_linked'],[sec,'public','finova_approved_session'],[sec,'finova_security','assert_approved_rpc_caller']])await db.exec(extract(path,schema,name));
 await db.exec(readFileSync('supabase/releases/20270101-legacy-payroll-review/001.sql','utf8'));
 await q("update accounts set balance=5099.75,name='Synthetic payroll checking' where id=$1",[a]);
 const ids={keep:randomUUID(),false1:randomUUID(),false2:randomUUID(),late:randomUUID(),recurring:randomUUID()};
 await q(`insert into transactions(id,user_id,date,description,amount,type,category,"accountId",status,"recurringId") values
 ($1,$5,'2025-02-18','Actual Salary',1234.56,'income','Savings & Investments',$6,'Approved',null),
 ($2,$5,'2025-02-19','Salary',1234.56,'income','Salary',$6,'Approved',null),
 ($3,$5,'2025-02-18','Scheduled Salary',2345.67,'income','Salary',$6,'Approved',$7),
 ($4,$5,'2025-11-20','Synthetic later payment',-100.25,'expense','Groceries',$6,'Approved',null)`,[ids.keep,ids.false1,ids.false2,ids.late,u,a,ids.recurring]);
 await q('insert into account_shares values($1,$2,$3,false)',[a,u,m]);
 return {ids,request:{account_id:a,retain_id:ids.keep,reject_ids:[ids.false1,ids.false2],source_date:'2025-02-18',source_amount:'1234.56',source_ref:'Synthetic issuer payroll fixture',source_hash:'a'.repeat(64),anchor_date:'2025-11-20',anchor_amount:'5200.00',anchor_ref:'Synthetic later statement cutoff',anchor_hash:'b'.repeat(64),same_day_after_cutoff_ids:[ids.late],reason:'Synthetic owner reviewed duplicate salary evidence',attested:true}};
}
