// TEST ONLY: independently reviewed synthetic statement, no production or actual owner data.
import assert from 'node:assert/strict';
import {randomUUID,createHash} from 'node:crypto';
import {readFileSync} from 'node:fs';
import {PGlite} from '@electric-sql/pglite';
const [D]=process.argv.slice(2);const db=new PGlite(D+'/db'),{owner,member}=JSON.parse(readFileSync(D+'/threshold-sql-proof.json','utf8'));
const q=(sql,p=[])=>db.query(sql,p).then(r=>r.rows),e=sql=>db.exec(sql),v=async(sql,p=[])=>Object.values((await q(sql,p))[0])[0],sha=s=>createHash('sha256').update(s).digest('hex');
const cust=randomUUID(),reviewer=randomUUID(),account=randomUUID(),review=randomUUID(),sourceRows=[];let running=100000;
try{
await e(`reset role;alter table account_shares add column if not exists owner_user_id uuid,add column if not exists show_balance boolean;create table if not exists budget_shares(id uuid,owner_user_id uuid);alter table budget_shared_transactions add column if not exists owner_user_id uuid,add column if not exists contributor_user_id uuid;alter table transactions add column if not exists "accountId" uuid,add column if not exists status text,add column if not exists amount numeric,add column if not exists date text;alter table transactions add primary key(id);`);
await q('insert into auth.users(id,email) values($1,$3),($2,$3)',[cust,reviewer,'synthetic-review@localhost.invalid']);
for(let i=1;i<=68;i++){const signed=i%2===0?-123:347;running+=signed;sourceRows.push({ordinal:i,source_key:String(i),basis:'issuer',date:'2026-01-01',time:'12:00:00',page:Math.ceil(i/20),physical_line:(i-1)%20+1,signed_minor:String(signed),running_minor:String(running),source_kind:i%2===0?'Synthetic card purchase':'Synthetic source deposit',source_class:'synthetic_native_movement',evidence_state:'classification_held',peer:null,book_candidate_ids:[]});}
const issuer=Buffer.from(JSON.stringify(sourceRows)),ownerBytes=Buffer.from('Synthetic owner confirms source-date closing anchor'),issuerSha=sha(issuer);
for(const row of sourceRows)row.source_hash=sha(issuerSha+':'+row.ordinal+':'+row.signed_minor+':'+row.running_minor);
await q("insert into accounts(id,user_id,type,currency,name,owner,balance) values($1,$2,'Checking','SAR','Synthetic dense checking',null,$3::numeric/100)",[account,owner,running]);
await e(readFileSync('supabase/test-only/recovered_bank_account_scope.sql','utf8'));await e(readFileSync('supabase/test-only/recovered_native_bank_statement_ledger.sql','utf8'));
const plan={account_id:account,issuer_sha256:issuerSha,owner_evidence_sha256:sha(ownerBytes),from_date:'2026-01-01',issuer_through:'2026-01-01',owner_through:'2026-01-01',opening_minor:'100000',issuer_closing_minor:String(running),closing_minor:String(running),issuer_count:68,rows:sourceRows};
const role=async(uid,r='authenticated')=>{await e('reset role');await q("select set_config('app.uid',$1,false),set_config('request.jwt.claim.sub',$1,false)",[uid]);await e('set role '+r);};
const snap=await v('select recovered_bank_scope_snapshot($1)',[owner]);
await role(cust,'finova_source_custodian');const dg=await v('select retain_recovered_native_bank_statement($1,$2,$3::jsonb,$4,$5)',[review,owner,JSON.stringify(plan),issuer,ownerBytes]);await role(reviewer,'finova_source_reviewer');await q('select confirm_recovered_native_bank_statement($1,$2,$3,$4)',[review,dg,issuer,ownerBytes]);await role(owner);const c=await v('select commit_recovered_native_bank_statement($1,$2)',[review,dg]);assert.equal(c.row_count,68);assert.equal(c.canonical_mutation,false);
const first=await v('select read_recovered_native_bank_statement($1,0,50)',[account]);const second=await v('select read_recovered_native_bank_statement($1,50,50)',[account]);assert.equal(first.rows.length,50);assert.equal(second.rows.length,18);assert.equal(first.row_count,68);assert.equal(second.rows[17].running_minor,String(running));
await role(member);await assert.rejects(v('select read_recovered_native_bank_statement($1,0,50)',[account]),/Owner scoped/);await e('reset role');assert.deepEqual(await v('select recovered_bank_scope_snapshot($1)',[owner]),snap);
console.log('PASS independent synthetic native statement 68 rows, exact pages 50/18, no economic posting or snapshot change');
}finally{await e('reset role');await db.close();}
