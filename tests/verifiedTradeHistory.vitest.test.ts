import {describe,expect,it} from 'vitest';
import {validateVerifiedTradeHistory,type BookTrade,type VerifiedTrade} from '../services/reconciliation/verifiedTradeHistory';
const t=(id:string,date:string,type:'buy'|'sell',quantity:string,price:string,total:string):BookTrade=>({id,date,type,quantity,price,total,symbol:'TEST',currency:'USD'});
const e=(hash:string,date:string,time:string,type:'buy'|'sell',quantity:string,price:string,total:string):VerifiedTrade=>({sourceHash:hash.repeat(64),date,time,type,quantity,price,total,symbol:'TEST',currency:'USD'});
const fixture=()=>{
 const book=[t('a','2025-03-01','buy','2','10','20'),t('duplicate','2025-03-01','buy','2','10','20'),t('b','2025-03-03','buy','2','20','40'),t('c','2025-03-03','sell','2','15','30')];
 return {symbol:'TEST',currency:'USD' as const,book,matched:[{id:'a',events:[e('a','2025-03-01','10:00:00','buy','2','10','20')]},{id:'b',events:[e('b','2025-03-03','09:10:00','buy','1','20','20'),e('c','2025-03-03','09:11:00','buy','1','20','20')]},{id:'c',events:[e('d','2025-03-03','09:12:00','sell','2','15','30')]}],duplicateIds:['duplicate'],expectedQuantity:'2',expectedAverage:'15',anchorBalance:'123.45',hasCorporateAction:false,completeStatementHistory:true};
};
describe('verified history preflight',()=>{
 it('matches complete broker chronology, keeps aggregate without duplication and preserves current cash',()=>{const p=validateVerifiedTradeHistory(fixture());expect(p.quantity).toBe('2');expect(p.weightedAverage).toBe('15');expect(p.fifoRealized).toBe('10');expect(p.weightedRealized).toBe('0');expect(p.cashDeltaInBookCurrency).toBe('20');expect(p.unchangedCashAnchor).toBe('123.45');expect(p.lots).toHaveLength(2);});
 it('rejects unproven deletion, incomplete scope and wrong position',()=>{expect(()=>validateVerifiedTradeHistory({...fixture(),duplicateIds:['c']})).toThrow();expect(()=>validateVerifiedTradeHistory({...fixture(),completeStatementHistory:false})).toThrow();expect(()=>validateVerifiedTradeHistory({...fixture(),expectedQuantity:'3'})).toThrow();});
 it('rejects double source identity and unsupported corporate action',()=>{const f=fixture();f.matched[1]!.events[0]!.sourceHash='a'.repeat(64);expect(()=>validateVerifiedTradeHistory(f)).toThrow();expect(()=>validateVerifiedTradeHistory({...fixture(),hasCorporateAction:true})).toThrow();});
 it('rejects ambiguous same-time side order and hidden fees',()=>{const f=fixture();f.matched[2]!.events[0]!.time='09:11:00';expect(()=>validateVerifiedTradeHistory(f)).toThrow();const g=fixture();g.matched[0]!.events[0]!.total='21';expect(()=>validateVerifiedTradeHistory(g)).toThrow();});
});
