import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {PGlite} from '@electric-sql/pglite';
// Pure synthetic replay only; the actual statement and book are independently tested privately.
const db=new PGlite();
try {
 const gcd=readFileSync('supabase/migrations/20261223151000_exact_execution_evidence_writer.sql','utf8');
 await db.exec('create role anon;create role authenticated;create role service_role;create role finova_source_custodian;create role finova_source_reviewer;');
 await db.exec(gcd.slice(gcd.indexOf('create function public.exact_numeric_gcd'),gcd.indexOf('create function public.preview_exact_execution_evidence')));
 const sql=readFileSync('supabase/test-only/recovered_broker_native_source_review.sql','utf8');
 await db.exec(sql.slice(sql.indexOf('create function public.rbr_rat'),sql.indexOf('create function public.rbr_project')));
 const make=(sequence,kind,symbol,quantity,amount_sar,datetime='2025-01-01T00:00:00')=>({sequence,kind,symbol,quantity,amount_sar,datetime});
 const replay=async(rows,actions=[],aliases={},disposition=null)=>(await db.query('select public.rbr_replay($1::jsonb,$2::jsonb,$3::jsonb,$4::jsonb) r',[JSON.stringify(rows),JSON.stringify(actions),JSON.stringify(aliases),disposition===null?null:JSON.stringify(disposition)])).rows[0].r;
 const rows=[make(1,'buy','AAA','3','-10.00000'),make(2,'sell','AAA','1','5.00000')];
 const p=await replay(rows);
 assert.deepEqual(p.open_settled_basis,{n:'20',d:'3'});
 assert.deepEqual(p.realized_settled_before_explicit_charges,{n:'5',d:'3'});
 assert.deepEqual(p.quantities.AAA,{n:'2',d:'1'});
 await assert.rejects(replay([...rows,make(3,'sell','AAA','3','15.00000')]),/Incomplete source FIFO inventory/);
 const pre=[make(1,'buy','BBB','20','-45.00000'),make(2,'sell','BBB','9','18.00000','2025-02-01T00:00:00'),{sequence:3,kind:'reversal',symbol:'BBB',quantity:null,amount_sar:'-14.00000',datetime:'2025-02-02T00:00:00'}];
 const actions=[{symbol:'BBB',numerator:'1',denominator:'10',adjusted_date:'2025-02-01'}];
 await assert.rejects(replay(pre,actions),/Incomplete source FIFO inventory|Unreviewed cash reversal/);
 const q=await replay(pre,actions,{}, {symbol:'BBB',sale_sequence:2,reversal_sequence:3,economic_quantity:'2'});
 assert.deepEqual(q.quantities.BBB,{n:'0',d:'1'});assert.deepEqual(q.open_settled_basis,{n:'0',d:'1'});assert.deepEqual(q.realized_settled_before_explicit_charges,{n:'-41',d:'1'});
 await assert.rejects(replay(pre,actions,{}, {symbol:'BBB',sale_sequence:2,reversal_sequence:3,economic_quantity:'3'}),/Reviewed economic disposition/);
 const tamper=structuredClone(pre);tamper[2].quantity='7';await assert.rejects(replay(tamper,actions,{}, {symbol:'BBB',sale_sequence:2,reversal_sequence:3,economic_quantity:'2'}),/Exact separate cash-only reversal/);
 console.log('PASS synthetic exact rational partial lot, split reversal, unknown/oversold/reversal tampering fail closed');
}finally{await db.close();}
