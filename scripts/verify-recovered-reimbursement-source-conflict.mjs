import {PGlite} from '@electric-sql/pglite';import assert from 'node:assert/strict';import {readFileSync} from 'node:fs';
const d=new PGlite();
try{
await d.exec("create role anon;create role authenticated;create table public.third_party_reimbursement_claims(transaction_id uuid,source_hash text,obligation_hash text,reversed_at timestamptz);create table public.recovered_bank_scope_rows(transaction_id uuid,source_hash text);create table public.recovered_bank_scope_legacy(transaction_id uuid);");
await d.exec(readFileSync('supabase/test-only/recovered_reimbursement_source_conflict_guard.sql','utf8'));
const a='00000000-0000-4000-8000-000000000001',b='00000000-0000-4000-8000-000000000002',c='00000000-0000-4000-8000-000000000003',h='a'.repeat(64),i='b'.repeat(64),j='c'.repeat(64);
await d.query('insert into recovered_bank_scope_rows values($1,$2)',[a,h]);
await assert.rejects(d.query('insert into third_party_reimbursement_claims values($1,$2,null,null)',[a,i]),/Reviewed bank source/);
await assert.rejects(d.query('insert into third_party_reimbursement_claims values($1,$2,null,null)',[b,h]),/Reviewed bank source/);
await assert.rejects(d.query('insert into third_party_reimbursement_claims values(null,$1,$2,null)',[i,h]),/Reviewed bank source/);
await d.query('insert into third_party_reimbursement_claims values($1,$2,null,null)',[b,i]);
await assert.rejects(d.query('insert into recovered_bank_scope_rows values($1,$2)',[b,j]),/Existing reimbursement evidence/);
await assert.rejects(d.query('insert into recovered_bank_scope_rows values($1,$2)',[c,i]),/Existing reimbursement evidence/);
await assert.rejects(d.query('insert into recovered_bank_scope_legacy values($1)',[b]),/Existing reimbursement evidence/);
await d.query('insert into recovered_bank_scope_legacy values($1)',[c]);
await assert.rejects(d.query('insert into third_party_reimbursement_claims values($1,$2,null,null)',[c,j]),/Reviewed bank source/);
console.log('PASS no dual source or transaction claims in both directions; independent claims retained');
}finally{await d.close();}
