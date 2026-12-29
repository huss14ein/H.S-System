import {describe,it,expect} from 'vitest';
import {filterTransactionsForLedgerView,type TransactionLedgerFilters} from '../utils/transactionLedgerFilters';
import type {Transaction} from '../types';
const t=(id:string,status:'Approved'|'Pending')=>({id,status,date:'2026-12-29',category:'Groceries',type:'expense',accountId:'cash',amount:-10,description:id}) as Transaction;
const filters:TransactionLedgerFilters={accountId:'all',month:'2026-12',allMonths:true,nature:'all',expenseType:'all',budgetCategory:'all',recordedTransactionId:'approved'};
describe('recorded report exact transaction view',()=>{
 it('owner-only exact approved row and no fallback on missing',()=>{const rows=[t('approved','Approved'),t('second','Approved'),t('pending','Pending')];expect(filterTransactionsForLedgerView(rows,filters,28,{mode:'owner'}).map(r=>r.id)).toEqual(['approved']);expect(filterTransactionsForLedgerView(rows,{...filters,recordedTransactionId:'pending'},28,{mode:'owner'})).toEqual([]);expect(filterTransactionsForLedgerView(rows,filters,28,{mode:'collaborator',governanceReady:false})).toEqual([]);expect(filterTransactionsForLedgerView(rows,filters)).toEqual([]);});
});
