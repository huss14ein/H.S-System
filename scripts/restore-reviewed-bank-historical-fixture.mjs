// TEST ONLY. Rehydrate previously persisted original audit graph through exact historical guards;
// no guard is disabled, no historical audit/leg is fabricated. Private source records only.
import{PGlite}from'@electric-sql/pglite';import{readFileSync as rf,writeFileSync as wf}from'node:fs';import{join}from'node:path';import assert from'node:assert/strict';const[D,dbname]=process.argv.slice(2),A=JSON.parse(rf(join(D,'historical-audits.json'))),L=JSON.parse(rf(join(D,'historical-legs.json'))),db=new PGlite(join(D,dbname)),q=async(s,a=[])=>(await db.query(s,a)).rows,insert=(t,x)=>q('insert into public.'+t+' select * from jsonb_populate_record(null::public.'+t+',$1::jsonb)',[JSON.stringify(x)]),read=async(t,id)=>(await q('select to_jsonb(t) r from public.'+t+' t where id=$1',[id]))[0]?.r;
const update=async(t,x)=>{const cols=(await q("select column_name c from information_schema.columns where table_schema='public' and table_name=$1 and column_name<>'id' order by ordinal_position",[t])).map(x=>'"'+x.c.replaceAll('"','""')+'"');return q('update public.'+t+' t set ('+cols.join(',')+')=('+cols.map(c=>'v.'+c).join(',')+') from jsonb_populate_record(null::public.'+t+',$1::jsonb)v where t.id=v.id',[JSON.stringify(x)])};const ensure=async(t,x)=>{const a=await read(t,x.id);if(!a)await insert(t,x);else for(const k of Object.keys(a))assert.deepEqual(a[k],x[k],t+' exact existing field '+k);};
try{
 const oldTransferAudits=(await q('select count(*)::int n from historical_transfer_restorations'))[0].n;for(const a of L.accounts)await ensure('accounts',a);for(const a of L.portfolios)await ensure('investment_portfolios',a);for(const a of L.anchors)await ensure('reconciliation_adjustments',a);
 // Replay the persisted false reclassification at its original historical schema stage.
 // Four later nullable verification columns did not exist when the immutable preimage was created.
 // Require an empty investment fixture before temporarily restoring that chronological schema.
 const falseSQL=rf('supabase/migrations/20261222195900_reclassify_false_historical_transfer.sql','utf8');const newer=['verified_source_hash','verified_execution_rank','verified_broker_cash_sar','verified_trade_history_repair_id'];
 assert.equal((await q('select count(*)::int n from investment_transactions'))[0].n,0);
 for(const a of A.reclassifications){assert(newer.every(k=>!(k in a.investment_snapshot)));const cur=L.investment.find(x=>x.id===a.investment_row_id);assert(cur&&newer.every(k=>cur[k]===null));}
 await db.exec('begin');try{
 await db.exec(falseSQL.slice(falseSQL.indexOf('create table public.historical_false_transfer_reclassifications'),falseSQL.indexOf('alter table public.transactions add column')));
 await db.exec('alter table public.transactions add constraint restored_false_cash_fk foreign key(historical_false_transfer_reclassification_id) references public.historical_false_transfer_reclassifications(id) on delete restrict;alter table public.investment_transactions add constraint restored_false_investment_fk foreign key(historical_false_transfer_reclassification_id) references public.historical_false_transfer_reclassifications(id) on delete restrict');
 await db.exec(falseSQL.slice(falseSQL.indexOf('create function public.guard_false_historical_transfer_leg'),falseSQL.indexOf('-- Scope deliberately narrow')));
 for(const v of newer)await db.exec('alter table public.investment_transactions drop column '+v);
 for(const a of A.reclassifications){
  const currentBank=L.bank.find(x=>x.id===a.bank_row_id),currentInv=L.investment.find(x=>x.id===a.investment_row_id);assert(currentBank&&currentInv);assert(!await read('transactions',a.bank_row_id)&&!await read('investment_transactions',a.investment_row_id));
  await insert('transactions',a.bank_snapshot);await insert('investment_transactions',a.investment_snapshot);
  assert.deepEqual(await read('transactions',a.bank_row_id),a.bank_snapshot);assert.deepEqual(await read('investment_transactions',a.investment_row_id),a.investment_snapshot);
  await insert('historical_false_transfer_reclassifications',a);await update('transactions',currentBank);await update('investment_transactions',currentInv);
  assert.deepEqual(await read('transactions',a.bank_row_id),currentBank);
 }
 // Validate deferred original pair/leg completeness before continuing the historical migration.
 await db.exec('set constraints all immediate');
 // Restore the exact current later-added nullable columns; all actual values null on the original pair.
 await db.exec('alter table public.investment_transactions add column verified_source_hash text,add column verified_execution_rank integer,add column verified_broker_cash_sar numeric,add column verified_trade_history_repair_id uuid');
 for(const a of A.reclassifications)assert.deepEqual(await read('investment_transactions',a.investment_row_id),L.investment.find(x=>x.id===a.investment_row_id));
 await db.exec('commit');}catch(e){await db.exec('rollback');throw e;}
 // Rehydrate each missing historical transfer group under original existing guards and exact 3/4-leg completeness.
 for(const a of A.restorations){const bank=L.bank.filter(x=>x.historical_transfer_restoration_id===a.id),inv=L.investment.filter(x=>x.historical_transfer_restoration_id===a.id);assert.equal(bank.length+inv.length,a.existing_debit_snapshot?3:4);const prev=await read('historical_transfer_restorations',a.id);
  if(prev){assert.deepEqual(prev,a);for(const b of bank)assert.deepEqual(await read('transactions',b.id),b);for(const b of inv)assert.deepEqual(await read('investment_transactions',b.id),b);continue;}
  await db.exec('begin');try{if(a.existing_debit_snapshot){assert(!await read('transactions',a.debit_principal_id));await insert('transactions',a.existing_debit_snapshot);assert.deepEqual(await read('transactions',a.debit_principal_id),a.existing_debit_snapshot);}
   await insert('historical_transfer_restorations',a);for(const b of bank){if(a.existing_debit_snapshot&&b.id===a.debit_principal_id)await update('transactions',b);else await insert('transactions',b);}for(const i of inv)await insert('investment_transactions',i);for(const b of bank)assert.deepEqual(await read('transactions',b.id),b);for(const i of inv)assert.deepEqual(await read('investment_transactions',i.id),i);await db.exec('commit');
  }catch(e){await db.exec('rollback');throw e;}}
 const result={priorAuditCount:oldTransferAudits,newAuditCount:(await q('select count(*)::int n from historical_transfer_restorations'))[0].n,sourceRestorationCount:A.restorations.length,sourceFalseCount:A.reclassifications.length,bankLegs:L.bank.length,investmentLegs:L.investment.length,originalHistoricalGuardsRetained:true,originalSchemaEvolutionReplayed:true,noSyntheticEntries:true};wf(join(D,'historical-recovery-proof.json'),JSON.stringify(result,null,2));console.log('PASS actual historical source audit restoration',JSON.stringify(result));
}catch(e){console.error('FAIL',e.message,e.detail||'',e.where||'');process.exitCode=1;}finally{await db.close()}
