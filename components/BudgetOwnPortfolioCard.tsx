import React from 'react';
import type { Budget } from '../types';
import BudgetCardShell from './BudgetCardShell';
import BudgetCardMetricsBlocks, { type BudgetCardMetricsModel } from './BudgetCardMetricsBlocks';
import BudgetUsageDial from './BudgetUsageDial';
import { ChevronRightIcon } from './icons/ChevronRightIcon';
import { PencilIcon } from './icons/PencilIcon';
import { TrashIcon } from './icons/TrashIcon';
import InfoHint from './InfoHint';
import {
    budgetTierBadgeClasses,
    budgetUtilizationBadgeClasses,
    type BudgetTierVisual,
    type BudgetUtilizationLabel,
} from '../services/budgetCardVisuals';

export type OwnPortfolioBudgetRow = Budget &
    BudgetCardMetricsModel & {
        budgetTier?: BudgetTierVisual;
        trendDelta?: number;
        trendDirection?: 'up' | 'down' | 'flat';
    };

export type BudgetOwnPortfolioCardProps = {
    budget: OwnPortfolioBudgetRow;
    budgetView: 'Monthly' | 'Weekly' | 'Daily' | 'Yearly';
    currentYear: number;
    periodWindowLabel?: string;
    expanded: boolean;
    getCategoryHint: (category: string) => string;
    formatCurrencyString: (amount: number, opts?: { digits?: number }) => string;
    onNavigateToTransactions: (budget: OwnPortfolioBudgetRow) => void;
    onToggleExpand: (id: string) => void;
    onEdit: (budget: OwnPortfolioBudgetRow) => void;
    onDelete: (budget: OwnPortfolioBudgetRow) => void;
    onBorrowFromNextMonth?: (budget: OwnPortfolioBudgetRow) => void;
    canDelete: boolean;
    dataBudgetCategory?: string;
};

const BudgetOwnPortfolioCard: React.FC<BudgetOwnPortfolioCardProps> = React.memo(function BudgetOwnPortfolioCard({
    budget,
    budgetView,
    currentYear,
    periodWindowLabel,
    expanded,
    getCategoryHint,
    formatCurrencyString,
    onNavigateToTransactions,
    onToggleExpand,
    onEdit,
    onDelete,
    onBorrowFromNextMonth,
    canDelete,
    dataBudgetCategory,
}) {
    const utilLabel = (budget.monthlyAnnualEvidence?(budget.monthlyAnnualEvidence.decision==='over'?'Critical':budget.monthlyAnnualEvidence.decision==='unverified'?'Watch':'Healthy'):budget.budgetEvidenceUnverified||budget.annualCapUnverified||budget.annualZeroCap?'Watch':budget.utilizationLabel??'Healthy') as BudgetUtilizationLabel;
    const periodBadge =
        (budget.period ?? 'monthly') === 'yearly'
            ? 'Yearly total'
            : (budget.period ?? 'monthly') === 'weekly'
              ? 'Weekly'
              : (budget.period ?? 'monthly') === 'daily'
                ? 'Daily'
                : 'Monthly';

    return (
        <article
            data-budget-category={dataBudgetCategory ?? budget.category}
            className={`group flex h-full min-h-0 w-full flex-col text-left rounded-2xl focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-offset-2 focus-visible:ring-primary/80 transition-shadow duration-200 hover:shadow-md ${expanded ? 'md:col-span-2' : ''}`}
            onClick={e=>{if(e.target instanceof Element&&e.currentTarget.contains(e.target)&&!e.target.closest('button,a,input,select,textarea,[role="button"]'))onNavigateToTransactions(budget);}}
        >
            <BudgetCardShell utilizationLabel={utilLabel} budgetTier={budget.budgetTier ?? 'Optional'}>
                <div className="flex min-h-0 flex-1 flex-col">
                    <div className="flex shrink-0 gap-3 sm:gap-4">
                        {!budget.monthlyAnnualEvidence&&!budget.budgetEvidenceUnverified&&!budget.annualCapUnverified&&!budget.annualZeroCap&&<BudgetUsageDial percentage={budget.percentage} utilizationLabel={utilLabel} size={58} />}
                        <div className="min-w-0 flex-1">
                            <div className="flex flex-wrap items-start justify-between gap-x-2 gap-y-2">
                                <div className="min-w-0">
                                    <h3 className="text-lg sm:text-xl font-bold tracking-tight text-slate-900 inline-flex items-center gap-1.5">
                                        {budget.category}
                                        <InfoHint text={getCategoryHint(budget.category)} placement="bottom" />
                                    </h3>
                                    <span className="mt-2 inline-flex items-center rounded-full border border-slate-200/90 bg-white/80 px-2.5 py-0.5 text-[10px] font-bold uppercase tracking-wider text-slate-600 shadow-sm backdrop-blur-sm">
                                        {periodBadge}
                                    </span>
                                </div>
                                <div className="flex shrink-0 flex-row flex-wrap items-center justify-end gap-1.5">
                                    <span
                                        className={`text-[10px] font-semibold px-2 py-0.5 rounded-md ${budgetTierBadgeClasses(budget.budgetTier ?? 'Optional')}`}
                                    >
                                        {budget.budgetTier ?? 'Optional'}
                                    </span>
                                    <span
                                        className={`text-[10px] font-semibold px-2 py-0.5 rounded-md ${budgetUtilizationBadgeClasses(utilLabel)}`}
                                    >
                                        {budget.monthlyAnnualEvidence?.decision==='unverified'||budget.budgetEvidenceUnverified||budget.annualCapUnverified?'Not verified':budget.annualZeroCap?'Zero approved cap':utilLabel}
                                    </span>
                                </div>
                            </div>
                            <button type="button" className="mt-2 text-xs text-primary font-semibold underline focus-visible:ring-2 leading-snug" onClick={() => onNavigateToTransactions(budget)}>
                                View transactions
                            </button>
                        </div>
                    </div>

                    <BudgetCardMetricsBlocks
                        budget={budget}
                        budgetView={budgetView}
                        currentYear={currentYear}
                        formatCurrencyString={formatCurrencyString}
                        periodWindowLabel={periodWindowLabel}
                    />

                    <div className="min-h-[1px] flex-1" aria-hidden />

                    <div className="mt-auto flex shrink-0 flex-wrap justify-end items-center gap-1 border-t border-slate-200/50 pt-3">
                        {!budget.budgetEvidenceUnverified && (!budget.monthlyAnnualEvidence || budget.monthlyAnnualEvidence.evidenceComplete && budget.monthlyAnnualEvidence.annualRemainingSar!=null && budget.monthlyAnnualEvidence.annualRemainingSar>=0) && budgetView === 'Monthly' &&
                            (budget.nextMonthAvailableSar ?? 0) > 0 &&
                            (budget.percentage ?? 0) >= 90 &&
                            onBorrowFromNextMonth && (
                                <button
                                    type="button"
                                    onClick={(e) => {
                                        e.stopPropagation();
                                        onBorrowFromNextMonth(budget);
                                    }}
                                    className="mr-auto px-2 py-1 text-[10px] font-semibold rounded-lg bg-indigo-50 text-indigo-900 border border-indigo-200 hover:bg-indigo-100"
                                >
                                    Borrow from next month
                                </button>
                            )}
                        <button
                            type="button"
                            onClick={(e) => {
                                e.stopPropagation();
                                onToggleExpand(budget.id);
                            }}
                            className="p-2 text-slate-400 hover:text-primary rounded-lg hover:bg-white/80"
                            title={expanded ? 'Compact card' : 'Expand card'}
                            aria-label={expanded ? 'Compact card' : 'Expand card'}
                        >
                            <ChevronRightIcon className={`h-4 w-4 transition-transform ${expanded ? 'rotate-90' : ''}`} />
                        </button>
                        <button
                            type="button"
                            onClick={(e) => {
                                e.stopPropagation();
                                onEdit(budget);
                            }}
                            className="p-2 text-slate-400 hover:text-primary rounded-lg hover:bg-white/80"
                            title="Edit budget"
                            aria-label="Edit budget"
                        >
                            <PencilIcon className="h-4 w-4" />
                        </button>
                        <button
                            type="button"
                            disabled={!canDelete}
                            onClick={(e) => {
                                e.stopPropagation();
                                onDelete(budget);
                            }}
                            className="p-2 text-slate-400 hover:text-rose-600 rounded-lg hover:bg-rose-50 disabled:opacity-40"
                            title="Delete budget"
                            aria-label="Delete budget"
                        >
                            <TrashIcon className="h-4 w-4" />
                        </button>
                    </div>
                </div>
            </BudgetCardShell>
        </article>
    );
});

export default BudgetOwnPortfolioCard;
