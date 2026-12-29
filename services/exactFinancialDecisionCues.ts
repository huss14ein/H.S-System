/** Conditional review cues derived only from the displayed exact scenario; never an actual recommendation or posting. */
import type {projectCashScenario} from './sourceCashflowScenario';
import type {projectGoalScenario} from './exactGoalScenario';
import type {projectWealthRisk} from './exactWealthRiskScenario';
export type DecisionCue={id:string;message:string;evidence:string};
export function wealthDecisionCues(r:ReturnType<typeof projectWealthRisk>):DecisionCue[]{
 const out:DecisionCue[]=[];
 if(r.liquidShortfall.n>0n)out.push({id:'buffer',message:'Review the cash buffer before considering any new allocation. Do not treat restricted assets as spendable cash.',evidence:'Scenario unrestricted cash versus entered protected liquidity buffer'});
 if(r.assets.some(a=>a.overCap))out.push({id:'concentration',message:'Review diversification of assets above your entered concentration cap; this is an exposure review, not a sell order.',evidence:'Scenario asset weights and explicitly entered single-asset cap'});
 if(r.classes.some(a=>a.exposureDifference.n!==0n))out.push({id:'allocation',message:'Compare actual source-qualified exposures with the hypothetical target gaps before considering rebalancing.',evidence:'Entered target mix versus hypothetical exposure gaps'});
 if(r.stressChange.n<0n)out.push({id:'stress',message:'Check whether the entered downside scenario would conflict with protected goals or liquidity needs.',evidence:'Entered downside price changes and scenario stress change'});
 out.push({id:'funding',message:r.allowedContribution===null?'New investment funding remains held until the protected goal and surplus evidence is available.':'The contribution limit is conditional on the entered surplus and protected goal; verify real cash before acting.',evidence:'Configured goal protection and explicitly entered hypothetical monthly surplus'});
 return out;
}
export function cashflowDecisionCues(r:ReturnType<typeof projectCashScenario>):DecisionCue[]{
 const out:DecisionCue[]=[];
 if(!r.complete)out.push({id:'coverage',message:'Do not treat the known-line subtotal as available surplus. Resolve the listed source gaps and missing assumptions first.',evidence:'Source review issues and scenario completeness'});
 if(r.rows.some(x=>x.afterProtection<0n))out.push({id:'cycle-shortfall',message:'Review the shortfall cycles and dated spending or income assumptions; keep confirmed obligations and protected savings intact.',evidence:'Cycle-by-cycle after-protection balances and dated line-item drilldown'});
 if(r.complete&&r.annual>0n&&r.rows.some(x=>x.afterProtection<0n))out.push({id:'timing',message:'Positive annual surplus does not remove a deficit in an individual cycle. Review timing before making additional commitments.',evidence:'Conditional annual surplus and individual negative cycles'});
 if(r.complete&&r.rows.every(x=>x.afterProtection>=0n))out.push({id:'conditional',message:'Compare this entered plan with verified actual period cashflow before treating any residual as investable.',evidence:'All entered cycle balances are nonnegative; actual period cashflow remains separate'});
 return out;
}
export function goalDecisionCues(r:ReturnType<typeof projectGoalScenario>):DecisionCue[]{
 const out:DecisionCue[]=[];
 if(r.rows.some(x=>x.protectedFloorShortfallMinor>0n))out.push({id:'protection',message:'Resolve the projected protected-goal funding shortfall before allocating to lower-priority goals.',evidence:'Monthly protected-floor shortfalls in the shared scenario pool'});
 if(r.goals.some(x=>x.shortfallAtDeadlineMinor!==null&&x.shortfallAtDeadlineMinor>0n))out.push({id:'deadline',message:'Compare a different target date or contribution assumption for goals with a projected deadline shortfall; do not change recorded goals automatically.',evidence:'Goal-by-goal deadline shortfall and scenario attainment date'});
 if(r.goals.some(x=>x.shortfallAtDeadlineMinor===null))out.push({id:'horizon',message:'Extend or revise the scenario horizon where the target date cannot yet be assessed.',evidence:'Deadline shortfall unavailable within the entered projection'});
 if(r.totalUnallocated>0n)out.push({id:'unallocated',message:'Unallocated hypothetical contributions are not actual available cash. Confirm the real funding source before any reservation.',evidence:'One shared hypothetical contribution pool, allocated and unallocated exactly once'});
 if(out.length===0)out.push({id:'conditional',message:'Review recorded goals and source-qualified actual funding before applying any changes, even when the entered scenario meets targets.',evidence:'Entered goal deadlines and scenario allocations; no actual funding assumed'});
 return out;
}
