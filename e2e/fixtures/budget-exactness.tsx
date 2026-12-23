import React from 'react';
import {createRoot} from 'react-dom/client';
import BudgetOwnPortfolioCard from '../../components/BudgetOwnPortfolioCard';
import BudgetCardMetricsBlocks from '../../components/BudgetCardMetricsBlocks';
import {yearlyBudgetDisplayEvidence,buildBudgetCardVisualMetrics} from '../../services/budgetCardMetrics';
import {evaluateStrictBudgetDecision} from '../../services/strictBudgetEvidenceDecision';
import {evaluateTransactionBudgetCoverageState} from '../../services/transactionBudgetCoverage';
import type {Budget} from '../../types';
const row=(limit:number,period:Budget['period']='monthly')=>({id:'synthetic',category:'Food',year:2026,month:1,period,limit} as Budget);
const format=(n:number)=>n.toFixed(2);
const model=(rows:Budget[])=>{const evidence=yearlyBudgetDisplayEvidence('Food',2026,rows,1),cap=evidence.annualApprovedSar??0;return {...rows[0],...buildBudgetCardVisualMetrics({budgetView:'Yearly',period:'yearly',limit:cap,spentPeriod:10,spentYtd:10,annualEnvelopeLimit:0}),...evidence,displayLimit:cap};};
const inputs={category:'Food',finKey:{year:2026,month:1},monthStartDay:1,budgets:[row(100),row(1000,'yearly')],monthSpentSar:95,ytdSpentSar:100,upcomingSar:10,evidenceComplete:true};
const coverage=(complete:boolean)=>{const decision=evaluateStrictBudgetDecision({...inputs,evidenceComplete:complete});return evaluateTransactionBudgetCoverageState({transactionType:'expense',hasAmount:true,budgetCategory:'Food',useSplitExpense:false,splitCoverage:[],budgetCoverageSummary:{limitSar:1000,spentSar:100,remainingSar:900},inputAmountSar:10,strictDecision:decision.status});};
const noop=()=>{};
function App(){return <main>
  <section id="own-projection"><BudgetOwnPortfolioCard budget={model([row(400)])} budgetView="Yearly" currentYear={2026} expanded={false} getCategoryHint={()=>'Synthetic'} formatCurrencyString={format} onNavigateToTransactions={noop} onToggleExpand={noop} onEdit={noop} onDelete={noop} canDelete={false}/></section>
  <section id="shared-owner-a"><BudgetCardMetricsBlocks budget={model([row(400)])} budgetView="Yearly" currentYear={2026} formatCurrencyString={format}/></section>
  <section id="shared-owner-b"><BudgetCardMetricsBlocks budget={model([row(12000,'yearly')])} budgetView="Yearly" currentYear={2026} formatCurrencyString={format}/></section>
  <section id="strict-over">{coverage(true).title}</section>
  <section id="strict-unverified">{coverage(false).title}</section>
</main>;}
createRoot(document.getElementById('root')!).render(<App/>);
