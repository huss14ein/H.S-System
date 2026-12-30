import {useConsolidatedSourceHold} from '../components/SourceInvestmentAuthorityPanel';
import {recordedDebtTerms} from '../services/recordedDebtTerms';
import {usePrivacyMask} from '../context/PrivacyContext';

import React, { useState, useMemo, useContext, useEffect } from 'react';
import { DataContext } from '../context/DataContext';
import { AuthContext } from '../context/AuthContext';
import { Account, Liability, Page } from '../types';
import { isPersonalWealth, getPersonalAccounts, getPersonalTransactions } from '../utils/wealthScope';
import Card from '../components/Card';
import Modal from '../components/Modal';
import { ShieldCheckIcon } from '../components/icons/ShieldCheckIcon';
import { CreditCardIcon } from '../components/icons/CreditCardIcon';
import { HomeIcon } from '../components/icons/HomeIcon';
import { BanknotesIcon } from '../components/icons/BanknotesIcon';
import { PencilIcon } from '../components/icons/PencilIcon';
import RevaluationModal from '../components/reconciliation/RevaluationModal';
import { scheduleClearPageAction } from '../utils/scheduleClearPageAction';
import { toast } from '../context/ToastContext';
import { CheckCircleIcon } from '../components/icons/CheckCircleIcon';
import { useFormatCurrency } from '../hooks/useFormatCurrency';
import InfoHint from '../components/InfoHint';
import { useConfirmAction } from '../hooks/useConfirmAction';
import { summarizeLiabilityForConfirm } from '../utils/recordConfirmMessages';
import PageLayout from '../components/PageLayout';
import SectionCard from '../components/SectionCard';
import AIAdvisor from '../components/AIAdvisor';
import OwnerBadge from '../components/OwnerBadge';
import { liquidityRatio, debtServiceRatio } from '../services/liabilityMetrics';
import { countsAsIncomeForCashflowKpi } from '../services/transactionFilters';
import { debtStressScore } from '../services/debtEngines';
import { buildAmortizationSchedule } from '../services/debtAmortization';
import { useSelfLearning } from '../context/SelfLearningContext';
import { useCanonicalFinancialMetrics } from '../hooks/useCanonicalFinancialMetrics';
import { toSAR } from '../utils/currencyMath';
import { getCreditCardLinkedAccountIds } from '../services/creditCardLinking';
import {
    dateInRange,
    financialMonthKeyFromTransactionDate,
    financialMonthIsoKey,
    financialMonthLookbackRange,
    resolveMonthStartDayFromData,
} from '../utils/financialMonth';

type StatusFilter = 'active' | 'paid' | 'all';

function matchesStatusFilter(liability: Liability, filter: StatusFilter): boolean {
    const status = liability.status ?? 'Active';
    if (filter === 'all') return true;
    if (filter === 'active') return status === 'Active';
    return status === 'Paid';
}

const LiabilityModal: React.FC<{
    isOpen: boolean;
    onClose: () => void;
    onSave: (liability: Liability) => void;
    liabilityToEdit: Liability | null;
    goals: { id: string; name: string }[];
    creditAccounts: Account[];
}> = ({ isOpen, onClose, onSave, liabilityToEdit, goals, creditAccounts }) => {
    const { getLearnedDefault, trackFormDefault } = useSelfLearning();
    const confirmAction = useConfirmAction();
    const [name, setName] = useState('');
    const [type, setType] = useState<Liability['type']>('Personal Loan');
    const [amount, setAmount] = useState('');
    const [status, setStatus] = useState<Liability['status']>('Active');
    const [owner, setOwner] = useState('');
    const [goalId, setGoalId] = useState('');
    const [accountId, setAccountId] = useState('');
    const [apr, setApr] = useState('');
    const [minPayment, setMinPayment] = useState('');
    const [maturityDate, setMaturityDate] = useState('');
    const [payoffPriority, setPayoffPriority] = useState('');

    React.useEffect(() => {
        if (liabilityToEdit) {
            setName(liabilityToEdit.name);
            setType(liabilityToEdit.type);
            setAmount(String(Math.abs(liabilityToEdit.amount)));
            setStatus(liabilityToEdit.status ?? 'Active');
            setOwner(liabilityToEdit.owner ?? '');
            setGoalId(liabilityToEdit.goalId ?? '');
            setAccountId(liabilityToEdit.accountId ?? '');
            setApr(liabilityToEdit.apr != null ? String(liabilityToEdit.apr) : '');
            setMinPayment(liabilityToEdit.minPayment != null ? String(liabilityToEdit.minPayment) : '');
            setMaturityDate(liabilityToEdit.maturityDate ?? '');
            setPayoffPriority(liabilityToEdit.payoffPriority != null ? String(liabilityToEdit.payoffPriority) : '');
        } else {
            const learnedType = getLearnedDefault('liability-add', 'type') as Liability['type'] | undefined;
            const validTypes: Liability['type'][] = ['Credit Card', 'Loan', 'Personal Loan', 'Mortgage', 'Receivable'];
            setName('');
            setType(learnedType && validTypes.includes(learnedType) ? learnedType : 'Personal Loan');
            setAmount('');
            setStatus('Active');
            setOwner('');
            setGoalId('');
            setAccountId('');
            setApr('');
            setMinPayment('');
            setMaturityDate('');
            setPayoffPriority('');
        }
    }, [liabilityToEdit, isOpen, getLearnedDefault]);

    const handleSubmit = async (e: React.FormEvent) => {
        e.preventDefault();
        const value = liabilityToEdit
            ? Math.abs(Number(liabilityToEdit.amount) || 0)
            : Math.abs(parseFloat(amount) || 0);
        const ok = await confirmAction(
            summarizeLiabilityForConfirm({
                name,
                type,
                amount: value,
                isEdit: !!liabilityToEdit,
            }),
        );
        if (!ok) return;
        const newLiability: Liability = {
            id: liabilityToEdit ? liabilityToEdit.id : `liab${Date.now()}`,
            name,
            type,
            amount: type === 'Receivable' ? value : -value,
            status,
            goalId: goalId || undefined,
            owner: owner.trim() || undefined,
            ...(type === 'Credit Card' && accountId.trim() !== '' ? { accountId: accountId.trim() } : {}),
            ...(apr.trim() !== '' ? { apr: Number(apr) } : {}),
            ...(minPayment.trim() !== '' ? { minPayment: Number(minPayment) } : {}),
            ...(maturityDate.trim() !== '' ? { maturityDate: maturityDate.trim() } : {}),
            ...(payoffPriority.trim() !== '' ? { payoffPriority: Number(payoffPriority) } : {}),
        };
        onSave(newLiability);
        if (!liabilityToEdit) trackFormDefault('liability-add', 'type', type);
        onClose();
    };

    const isReceivable = type === 'Receivable';

    return (
        <Modal isOpen={isOpen} onClose={onClose} title={liabilityToEdit ? 'Edit Entry' : 'Add Liability'}>
            <form onSubmit={handleSubmit} className="space-y-4">
                <div>
                    <label className="block text-sm font-medium text-gray-700 mb-1 flex items-center">
                        {isReceivable ? 'Description (who owes you)' : 'Liability Name'}
                        <InfoHint text={isReceivable ? "e.g. Friend's name, client name, or 'Personal loan to Ahmad'" : "A clear name (e.g. Car Loan, Mortgage) for tracking and net worth."} hintId="liability-name" hintPage="Liabilities" />
                    </label>
                    <input type="text" placeholder={isReceivable ? "e.g. Ahmad - Personal loan" : "Liability Name"} value={name} onChange={e => setName(e.target.value)} required className="input-base"/>
                </div>
                <div>
                    <label className="block text-sm font-medium text-gray-700 mb-1 flex items-center">Type <InfoHint text="Choose debt or money owed back to you; all are managed under liabilities." hintId="liability-type" hintPage="Liabilities" /></label>
                    <select value={type} onChange={e => setType(e.target.value as Liability['type'])} required className="select-base">
                        <option value="Credit Card">Credit Card</option>
                        <option value="Loan">Loan (e.g., Car, Institutional)</option>
                        <option value="Personal Loan">Personal Loan (from individual)</option>
                        <option value="Mortgage">Mortgage</option>
                        <option value="Receivable">Money Owed to Me (Receivable)</option>
                    </select>
                </div>
                <div>
                    <label className="block text-sm font-medium text-gray-700 mb-1 flex items-center">
                        {isReceivable ? 'Amount owed to you' : 'Total amount owed'}
                        <InfoHint text={isReceivable ? "Amount they owe you (outstanding)." : "Outstanding balance; affects net worth and Zakat deductible liabilities."} />
                    </label>
                    {liabilityToEdit ? (
                        <p className="text-xs text-slate-600 rounded-lg border border-slate-200 bg-slate-50 p-3">
                            Principal is locked here ({Math.abs(Number(liabilityToEdit.amount) || 0)}). Use <strong>Restate</strong> on the card for a principal restatement (no cash TX).
                        </p>
                    ) : (
                        <input type="number" step="any" min="0" placeholder="0" value={amount} onChange={e => setAmount(e.target.value)} required className="input-base"/>
                    )}
                </div>
                <div>
                    <label className="block text-sm font-medium text-gray-700 mb-1 flex items-center">Owner (optional) <InfoHint text="Leave blank for your own (counts in My net worth). Set e.g. Father for managed wealth (excluded from your net worth)." /></label>
                    <input type="text" placeholder="e.g. Father, Spouse or leave blank for yours" value={owner} onChange={e => setOwner(e.target.value)} className="input-base"/>
                </div>
                <div>
                    <label className="block text-sm font-medium text-gray-700 mb-1 flex items-center">
                        Link to goal (optional)
                        <InfoHint text="Connect this liability/receivable to a life goal for easier tracking and reconciliation." />
                    </label>
                    <select value={goalId} onChange={e => setGoalId(e.target.value)} className="select-base">
                        <option value="">No linked goal</option>
                        {goals.map((g) => (
                            <option key={g.id} value={g.id}>
                                {g.name}
                            </option>
                        ))}
                    </select>
                </div>
                {!isReceivable && (
                    <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
                        <div>
                            <label className="block text-sm font-medium text-gray-700 mb-1">APR % (optional)</label>
                            <input type="number" step="0.01" min="0" value={apr} onChange={(e) => setApr(e.target.value)} className="input-base" placeholder="e.g. 18" />
                        </div>
                        <div>
                            <label className="block text-sm font-medium text-gray-700 mb-1">Min payment (optional)</label>
                            <input type="number" step="any" min="0" value={minPayment} onChange={(e) => setMinPayment(e.target.value)} className="input-base" />
                        </div>
                        <div>
                            <label className="block text-sm font-medium text-gray-700 mb-1">Maturity date</label>
                            <input type="date" value={maturityDate} onChange={(e) => setMaturityDate(e.target.value)} className="input-base" />
                        </div>
                        <div>
                            <label className="block text-sm font-medium text-gray-700 mb-1">Payoff priority (1=highest)</label>
                            <input type="number" min="1" max="99" value={payoffPriority} onChange={(e) => setPayoffPriority(e.target.value)} className="input-base" />
                        </div>
                    </div>
                )}
                {type === 'Credit Card' && (
                    <div>
                        <label className="block text-sm font-medium text-gray-700 mb-1 flex items-center">
                            Linked Credit account (recommended)
                            <InfoHint text="Pick the Credit Card account used for card transactions. Net worth and Zakat use the liability balance as the source of truth; the account balance is kept in sync." />
                        </label>
                        <select value={accountId} onChange={(e) => setAccountId(e.target.value)} className="select-base">
                            <option value="">Not linked (legacy)</option>
                            {creditAccounts.map((a) => (
                                <option key={a.id} value={a.id}>
                                    {a.name} ({a.currency === 'USD' ? 'USD' : 'SAR'})
                                </option>
                            ))}
                        </select>
                        {creditAccounts.length === 0 && (
                            <p className="text-xs text-amber-700 mt-1">Add a Credit-type account under Accounts first, then link it here.</p>
                        )}
                    </div>
                )}
                {liabilityToEdit && (
                    <div>
                        <label className="block text-sm font-medium text-gray-700 mb-1">Status</label>
                        <select value={status} onChange={e => setStatus(e.target.value as Liability['status'])} className="select-base">
                            <option value="Active">Active (unpaid)</option>
                            <option value="Paid">Paid / Completed</option>
                        </select>
                        <p className="text-xs text-gray-500 mt-1">Mark as Paid to keep a reference without affecting totals.</p>
                    </div>
                )}
                <button type="submit" className="w-full btn-primary">Save</button>
            </form>
        </Modal>
    );
};

const LiabilityAmortizationPreview: React.FC<{ liability: Liability }> = ({ liability }) => {
    const { formatCurrencyString } = useFormatCurrency();
    const schedule = useMemo(() => {
        const principal = Math.abs(Number(liability.amount) || 0);
        if (!(principal > 0)) return null;
        if(liability.apr==null||!Number.isFinite(Number(liability.apr))||liability.apr<0)return null;
        const apr = Number(liability.apr) / 100;
        let months = 0;
        if (liability.maturityDate) {
            const end = new Date(liability.maturityDate);
            const now = new Date();
            if (!Number.isNaN(end.getTime()) && end > now) {
                months = Math.max(
                    1,
                    (end.getFullYear() - now.getFullYear()) * 12 + (end.getMonth() - now.getMonth()),
                );
            }
        }
        if (!months && liability.minPayment && liability.minPayment > 0) {
            // Approximate remaining term from level payment when maturity is unknown.
            const r = apr / 12;
            const pmt = Number(liability.minPayment);
            if (r > 0 && pmt > principal * r) {
                months = Math.ceil(Math.log(pmt / (pmt - principal * r)) / Math.log(1 + r));
            } else if (r===0&&pmt > 0) {
                months = Math.ceil(principal / pmt);
            }
        }
        if (!months || months > 600) return null;
        return buildAmortizationSchedule({ principal, aprAnnual: apr, months });
    }, [liability.amount, liability.apr, liability.maturityDate, liability.minPayment]);

    if (!schedule) return null;
    const firstRows = schedule.rows.slice(0, 3);
    return (
        <details className="mt-3 pt-3 border-t border-slate-100 text-xs text-slate-600">
            <summary className="cursor-pointer font-medium text-slate-700 select-none">
                Amortization preview · {formatCurrencyString(schedule.monthlyPayment, { digits: 0 })}/mo · total interest{' '}
                {formatCurrencyString(schedule.totalInterest, { digits: 0 })}
            </summary>
            <p className="mt-1 text-[11px] text-slate-500">
                Level-payment schedule from balance, APR, and maturity (or min payment). Illustrative — not a bank quote.
            </p>
            <table className="mt-2 w-full text-[11px]">
                <thead className="text-left text-slate-500">
                    <tr>
                        <th className="py-0.5 pr-2">#</th>
                        <th className="py-0.5 pr-2">Payment</th>
                        <th className="py-0.5 pr-2">Interest</th>
                        <th className="py-0.5 pr-2">Principal</th>
                        <th className="py-0.5">Balance</th>
                    </tr>
                </thead>
                <tbody>
                    {firstRows.map((r) => (
                        <tr key={r.period} className="border-t border-slate-50">
                            <td className="py-0.5 pr-2">{r.period}</td>
                            <td className="py-0.5 pr-2">{formatCurrencyString(r.payment, { digits: 0 })}</td>
                            <td className="py-0.5 pr-2">{formatCurrencyString(r.interest, { digits: 0 })}</td>
                            <td className="py-0.5 pr-2">{formatCurrencyString(r.principal, { digits: 0 })}</td>
                            <td className="py-0.5">{formatCurrencyString(r.balance, { digits: 0 })}</td>
                        </tr>
                    ))}
                    {schedule.rows.length > 3 && (
                        <tr>
                            <td colSpan={5} className="pt-1 text-slate-400">
                                … {schedule.rows.length - 3} more period(s)
                            </td>
                        </tr>
                    )}
                </tbody>
            </table>
        </details>
    );
};

const DebtCard: React.FC<{
  liability: Liability;
  onEdit: (l: Liability) => void;
  onRestate?: (l: Liability) => void;
  onMarkPaid: (l: Liability) => void;
  canMarkPaid: boolean;
  canEdit: boolean;
  onGoToAccounts?: () => void;
  onPayCard?: () => void;
  goalName?: string | null;
}> = ({ liability, onEdit, onRestate, onMarkPaid, canMarkPaid, canEdit, onGoToAccounts, onPayCard, goalName }) => {
    const { formatCurrencyString } = useFormatCurrency();
    const isPaid = (liability.status ?? 'Active') === 'Paid';
    const getIcon = (type: Liability['type']) => {
        const iconClass = "h-8 w-8";
        switch (type) {
            case 'Mortgage': return <HomeIcon className={`${iconClass} text-blue-500`} />;
            case 'Loan': return <ShieldCheckIcon className={`${iconClass} text-purple-500`} />;
            case 'Personal Loan': return <ShieldCheckIcon className={`${iconClass} text-indigo-500`} />;
            case 'Credit Card': return <CreditCardIcon className={`${iconClass} text-red-500`} />;
            default: return <CreditCardIcon className={`${iconClass} text-red-500`} />;
        }
    };
    return (
        <div className={`section-card flex flex-col justify-between hover:shadow-lg transition-shadow duration-300 ${isPaid ? 'opacity-90 border-l-4 border-slate-300 bg-slate-50/50' : ''}`}>
            <div className="flex justify-between items-start">
                <div className="flex items-center space-x-3">
                    {getIcon(liability.type)}
                    <div>
                        <h3 className="font-bold text-dark text-lg">{liability.name}</h3>
                        <p className="text-sm text-gray-500 flex items-center gap-2 flex-wrap">
                            {liability.type}
                            {isPaid && <span className="inline-flex items-center gap-1 px-1.5 py-0.5 rounded text-xs font-medium bg-slate-200 text-slate-700">Paid (reference)</span>}
                            <OwnerBadge owner={liability.owner} />
                            {goalName && <span className="inline-flex items-center gap-1 px-1.5 py-0.5 rounded text-xs font-medium bg-violet-100 text-violet-700">Goal: {goalName}</span>}
                        </p>
                    </div>
                </div>
                <div className="flex space-x-1 items-center">
                    {canEdit && (
                        <>
                            {onRestate && (
                                <button type="button" onClick={() => onRestate(liability)} className="px-1.5 py-0.5 text-[10px] font-medium text-emerald-700 border border-emerald-200 rounded hover:bg-emerald-50">Restate</button>
                            )}
                            <button type="button" onClick={() => onEdit(liability)} className="p-1 text-gray-400 hover:text-primary" aria-label="Edit"><PencilIcon className="h-4 w-4"/></button>
                        </>
                    )}
                    {canMarkPaid && !isPaid && (
                        <button type="button" onClick={() => onMarkPaid(liability)} className="p-1.5 text-gray-400 hover:text-emerald-600 flex items-center gap-1 text-xs font-medium" aria-label="Mark as paid" title="Mark as paid (keeps reference)"><CheckCircleIcon className="h-4 w-4"/><span className="hidden sm:inline">Paid</span></button>
                    )}
                    {!canEdit && onGoToAccounts && (
                        <button type="button" onClick={onGoToAccounts} className="text-xs text-primary hover:underline py-1">Manage in Accounts</button>
                    )}
                    {liability.type === 'Credit Card' && onPayCard && !isPaid && (
                        <button type="button" onClick={onPayCard} className="text-xs font-medium text-emerald-700 border border-emerald-200 rounded px-1.5 py-0.5 hover:bg-emerald-50">
                            Pay full balance
                        </button>
                    )}
                </div>
            </div>
            <div className="mt-4 text-right">
                <p className="text-sm text-gray-500">{isPaid ? 'Balance when paid (reference)' : 'Amount owed'}</p>
                <p className={`text-2xl font-semibold ${isPaid ? 'text-slate-600' : 'text-danger'}`}>{formatCurrencyString(Math.abs(liability.amount), { inCurrency: 'SAR', digits: 2 })}</p>
            </div>
            {(liability.apr != null || liability.minPayment != null || liability.maturityDate || liability.payoffPriority != null) && (
                <div className="mt-3 pt-3 border-t border-slate-100 grid grid-cols-2 gap-x-3 gap-y-1 text-xs text-slate-600">
                    {liability.apr != null && <span>APR: <strong className="text-slate-800">{liability.apr}%</strong></span>}
                    {liability.minPayment != null && (
                        <span>Min payment: <strong className="text-slate-800">{formatCurrencyString(liability.minPayment, { digits: 0 })}</strong></span>
                    )}
                    {liability.maturityDate && <span>Maturity: <strong className="text-slate-800">{liability.maturityDate}</strong></span>}
                    {liability.payoffPriority != null && (
                        <span>Payoff priority: <strong className="text-slate-800">#{liability.payoffPriority}</strong></span>
                    )}
                </div>
            )}
            {!isPaid && liability.type !== 'Credit Card' && Math.abs(liability.amount) > 0 && (
                <LiabilityAmortizationPreview liability={liability} />
            )}
        </div>
    );
};

const ReceivableCard: React.FC<{
  liability: Liability;
  onEdit: (l: Liability) => void;
  onRestate?: (l: Liability) => void;
  onMarkPaid: (l: Liability) => void;
  canMarkPaid: boolean;
  canEdit?: boolean;
  goalName?: string | null;
}> = ({ liability, onEdit, onRestate, onMarkPaid, canMarkPaid, canEdit = true, goalName }) => {
    const { formatCurrencyString } = useFormatCurrency();
    const isPaid = (liability.status ?? 'Active') === 'Paid';
    return (
        <div className={`section-card flex flex-col justify-between hover:shadow-lg transition-shadow duration-300 ${isPaid ? 'opacity-90 border-l-4 border-l-slate-300 bg-slate-50/50' : ''}`}>
            <div className="flex justify-between items-start">
                <div className="flex items-center space-x-3">
                    <BanknotesIcon className={`h-8 w-8 ${isPaid ? 'text-slate-400' : 'text-emerald-500'}`} />
                    <div>
                        <h3 className="font-bold text-dark text-lg">{liability.name}</h3>
                        <p className="text-sm text-gray-500 flex items-center gap-2 flex-wrap">
                            Owed to you
                            {isPaid && <span className="inline-flex items-center gap-1 px-1.5 py-0.5 rounded text-xs font-medium bg-slate-200 text-slate-700">Paid (reference)</span>}
                            {goalName && <span className="inline-flex items-center gap-1 px-1.5 py-0.5 rounded text-xs font-medium bg-violet-100 text-violet-700">Goal: {goalName}</span>}
                        </p>
                    </div>
                </div>
                <div className="flex space-x-1 items-center">
                    {canEdit && onRestate && (
                        <button type="button" onClick={() => onRestate(liability)} className="px-1.5 py-0.5 text-[10px] font-medium text-emerald-700 border border-emerald-200 rounded hover:bg-emerald-50">Restate</button>
                    )}
                    {canEdit && (
                        <button type="button" onClick={() => onEdit(liability)} className="p-1 text-gray-400 hover:text-primary" aria-label="Edit"><PencilIcon className="h-4 w-4"/></button>
                    )}
                    {canMarkPaid && !isPaid && (
                        <button type="button" onClick={() => onMarkPaid(liability)} className="p-1.5 text-gray-400 hover:text-emerald-600 flex items-center gap-1 text-xs font-medium" aria-label="Mark as paid" title="Mark as paid (keeps reference)"><CheckCircleIcon className="h-4 w-4"/><span className="hidden sm:inline">Paid</span></button>
                    )}
                </div>
            </div>
            <div className="mt-4 text-right">
                <p className="text-sm text-gray-500">{isPaid ? 'Amount when paid (reference)' : 'Amount owed to you'}</p>
                <p className={`text-2xl font-semibold ${isPaid ? 'text-slate-600' : 'text-emerald-700'}`}>{formatCurrencyString(Math.abs(liability.amount), { inCurrency: 'SAR', digits: 2 })}</p>
            </div>
        </div>
    );
};

interface LiabilitiesProps {
  setActivePage?: (page: Page) => void;
  triggerPageAction?: (page: Page, action: string) => void;
  pageAction?: string | null;
  clearPageAction?: () => void;
}
const Liabilities: React.FC<LiabilitiesProps> = ({ setActivePage, triggerPageAction, pageAction, clearPageAction }) => {
    const { data, addLiability, updateLiability, applyReconciliationAdjustment } = useContext(DataContext)!;
    const auth = useContext(AuthContext);
    const {held:combinedHeld}=useConsolidatedSourceHold();
    const {maskSensitive}=usePrivacyMask();
    const debtSourceHeld=combinedHeld||maskSensitive||!auth?.isAdmin||!data||data.accounts.some(a=>a.currency!=='SAR');
    const canRestate = String(auth?.userRole ?? '').trim().toLowerCase() !== 'restricted';
    const { formatCurrencyString } = useFormatCurrency();
    const { breakdown, sarPerUsd } = useCanonicalFinancialMetrics();
    const [isModalOpen, setIsModalOpen] = useState(false);
    const [liabilityToEdit, setLiabilityToEdit] = useState<Liability | null>(null);
    const [restateLiability, setRestateLiability] = useState<Liability | null>(null);
    const [statusFilter, setStatusFilter] = useState<StatusFilter>('active');

    const allLiabilities: Liability[] = useMemo(() => {
        const accounts = data?.accounts ?? [];
        const liabilities = data?.liabilities ?? [];
        const linkedCreditIds = getCreditCardLinkedAccountIds(liabilities);
        const creditCardDebts = accounts
            .filter(
                (a) =>
                    a.type === 'Credit' &&
                    (a.balance ?? 0) < 0 &&
                    !linkedCreditIds.has(String(a.id)),
            )
            .map((a: Account) => ({
                id: a.id,
                name: a.name,
                type: 'Credit Card' as const,
                amount: a.balance ?? 0,
                status: 'Active' as const,
                owner: a.owner?.trim() ? a.owner : undefined,
            }));
        return [...liabilities, ...creditCardDebts];
    }, [data?.liabilities, data?.accounts]);

    const allDebts = useMemo(() => allLiabilities.filter(l => (l.amount ?? 0) < 0), [allLiabilities]);
    const allReceivables = useMemo(() => allLiabilities.filter(l => (l.amount ?? 0) > 0), [allLiabilities]);
    const debts = useMemo(() => allDebts.filter(l => matchesStatusFilter(l, statusFilter)), [allDebts, statusFilter]);
    const receivables = useMemo(() => allReceivables.filter(l => matchesStatusFilter(l, statusFilter)), [allReceivables, statusFilter]);
    const liabilityIds = useMemo(() => new Set((data?.liabilities ?? []).map(l => l.id)), [data?.liabilities]);
    const goalNameById = useMemo(
        () => new Map<string, string>((data?.goals ?? []).map((g) => [g.id, g.name])),
        [data?.goals],
    );

    useEffect(() => {
        if (!pageAction || !pageAction.startsWith('open-restate')) return;
        if (!canRestate) {
            toast('Your role cannot post reconciliation adjustments.', 'error');
            return scheduleClearPageAction(clearPageAction);
        }
        const requestedId = pageAction.includes(':') ? pageAction.split(':').slice(1).join(':') : '';
        const candidates = [...allDebts, ...allReceivables].filter((l) => liabilityIds.has(l.id));
        const target = requestedId
            ? candidates.find((l) => l.id === requestedId) ?? null
            : candidates[0] ?? null;
        if (target) setRestateLiability(target);
        else toast('No liability found to restate.', 'info');
        return scheduleClearPageAction(clearPageAction);
    }, [pageAction, clearPageAction, canRestate, allDebts, allReceivables, liabilityIds]);

    /** Checking + savings only, SAR equivalent (mixed USD/SAR accounts). */
    const liquidCheckingSavingsSar = useMemo(() => {
        const accounts = getPersonalAccounts(data);
        return accounts
            .filter((a: Account) => a.type === 'Checking' || a.type === 'Savings')
            .reduce((s: number, a: Account) => {
                const cur = a.currency === 'USD' ? 'USD' : 'SAR';
                return s + Math.max(0, toSAR(Number(a.balance) || 0, cur, sarPerUsd));
            }, 0);
    }, [data, sarPerUsd]);

    const { totalDebt, totalReceivable, debtToAssetRatio, netPosition } = useMemo(() => {
        const personalLiabilities = (data as any)?.personalLiabilities ?? data?.liabilities ?? [];
        const allAccounts = data?.accounts ?? [];
        const linkedCc = getCreditCardLinkedAccountIds(personalLiabilities as Liability[]);
        /** Credit-card debt from accounts only when not already represented by a linked Credit Card liability. */
        const personalCreditCards = allAccounts
            .filter(
                (a: Account) =>
                    a.type === 'Credit' &&
                    (a.balance ?? 0) < 0 &&
                    isPersonalWealth(a) &&
                    !linkedCc.has(String(a.id)),
            )
            .map((a: Account) => ({
                id: a.id,
                name: a.name,
                type: 'Credit Card' as const,
                amount: a.balance ?? 0,
                status: 'Active' as const,
                owner: a.owner?.trim() ? a.owner : undefined,
            }));
        const personalAll = [...personalLiabilities, ...personalCreditCards];
        const personalDebts = personalAll.filter((l: { amount?: number }) => (l.amount ?? 0) < 0);
        const personalReceivables = personalAll.filter((l: { amount?: number }) => (l.amount ?? 0) > 0);
        const activeDebts = personalDebts.filter((l: { status?: string }) => (l.status ?? 'Active') === 'Active');
        const activeReceivables = personalReceivables.filter((l: { status?: string }) => (l.status ?? 'Active') === 'Active');
        const totalDebt = activeDebts.reduce((sum: number, liab: { amount?: number }) => sum + Math.abs(liab.amount ?? 0), 0);
        const totalReceivable = activeReceivables.reduce((sum: number, liab: { amount?: number }) => sum + (liab.amount ?? 0), 0);
        const totalAssets = breakdown.totalAssets;
        const debtToAssetRatio = totalAssets > 0 ? (totalDebt / totalAssets) * 100 : 0;
        const netPosition = totalReceivable - totalDebt;
        return { totalDebt, totalReceivable, debtToAssetRatio, netPosition };
    }, [data, breakdown]);

    const monthStartDay = useMemo(() => resolveMonthStartDayFromData(data), [data]);
    const terms=useMemo(()=>recordedDebtTerms(allDebts),[allDebts]);

    const { liquidityRatioVal, debtServicePct } = useMemo(() => {
        const liq = liquidityRatio(liquidCheckingSavingsSar, totalDebt);
        const txs = getPersonalTransactions(data);
        const now = new Date();
        const { start, end } = financialMonthLookbackRange(now, 6, monthStartDay);
        const incomes = txs.filter(
            (t: { date: string; type?: string; category?: string; amount?: number }) =>
                countsAsIncomeForCashflowKpi(t) && dateInRange(t.date, start, end),
        );
        const byM = new Map<string, number>();
        incomes.forEach((t: { date: string; amount?: number }) => {
            const k = financialMonthIsoKey(financialMonthKeyFromTransactionDate(t.date, monthStartDay));
            byM.set(k, (byM.get(k) ?? 0) + (Number(t.amount) || 0));
        });
        const avgMonthlyIncome =
            byM.size > 0 ? Array.from(byM.values()).reduce((a, b) => a + b, 0) / byM.size : 0;
        const annualDebtPayments = terms.monthlyPayments===null?null:terms.monthlyPayments*12;
        let dsr: number | null = null;
        if (!debtSourceHeld&&annualDebtPayments!==null&&avgMonthlyIncome>0&&byM.size===6)dsr=debtServiceRatio(annualDebtPayments,avgMonthlyIncome)*100;
        return { liquidityRatioVal: debtSourceHeld?null:liq, debtServicePct: dsr };
    }, [data,totalDebt,liquidCheckingSavingsSar,monthStartDay,terms,debtSourceHeld]);

    const debtPayoffOrder=terms.payoffOrder.map(x=>x.id);

    const debtStress = useMemo(() => {
        const allTxs = getPersonalTransactions(data);
        const now = new Date();
        const { start, end } = financialMonthLookbackRange(now, 6, monthStartDay);
        const txs = allTxs.filter(
            (t) => countsAsIncomeForCashflowKpi(t) && dateInRange(t.date, start, end),
        );
        const byM = new Map<string, number>();
        txs.forEach((t: { date: string; amount?: number }) => {
            const k = financialMonthIsoKey(financialMonthKeyFromTransactionDate(t.date, monthStartDay));
            byM.set(k, (byM.get(k) ?? 0) + (Number(t.amount) || 0));
        });
        const grossMonthly = byM.size > 0 ? Array.from(byM.values()).reduce((a, b) => a + b, 0) / byM.size : 0;
        return debtSourceHeld||terms.monthlyPayments===null||grossMonthly<=0||byM.size!==6?null:debtStressScore(terms.monthlyPayments,grossMonthly,liquidCheckingSavingsSar);
    }, [data,totalDebt,liquidCheckingSavingsSar,monthStartDay,terms,debtSourceHeld]);

    const liabilityValidationWarnings = useMemo(() => {
        const warnings: string[] = [];
        if (!Number.isFinite(sarPerUsd) || sarPerUsd <= 0) warnings.push('FX rate is invalid. Debt-to-asset and net worth ratios that use SAR conversion may be off.');
        const goalIds = new Set((data?.goals ?? []).map((g) => g.id));
        const rows = data?.liabilities ?? [];
        const badAmounts = rows.filter((l) => !Number.isFinite(Number(l.amount))).length;
        if (badAmounts > 0) warnings.push(`${badAmounts} manual liability row(s) have invalid amounts.`);
        const brokenLinks = rows.filter((l) => l.goalId && !goalIds.has(l.goalId)).length;
        if (brokenLinks > 0) warnings.push(`${brokenLinks} liability goal link(s) are stale (goal was deleted).`);
        const emptyName = rows.filter((l) => !String(l.name ?? '').trim()).length;
        if (emptyName > 0) warnings.push(`${emptyName} manual liability row(s) have empty names.`);
        const hasUsdCash = getPersonalAccounts(data).some(
            (a: Account) => (a.type === 'Checking' || a.type === 'Savings') && a.currency === 'USD',
        );
        if (hasUsdCash) warnings.push('Some cash accounts are in USD; liquidity uses SAR equivalent from your FX rate (header/settings).');
        if (totalDebt > 0 && debtServicePct == null) {
            warnings.push('Debt service cannot be estimated without recent categorized income (last 6 months).');
        }
        return warnings;
    }, [sarPerUsd, data?.goals, data?.liabilities, totalDebt, debtServicePct]);

    const liabilitiesAiContext = useMemo(() => {
        const activeDebtsOnly = allDebts.filter((l) => (l.status ?? 'Active') === 'Active' && (l.amount ?? 0) < 0);
        const byType = new Map<string, number>();
        for (const l of activeDebtsOnly) {
            const k = l.type || 'Other';
            byType.set(k, (byType.get(k) ?? 0) + Math.abs(Number(l.amount) || 0));
        }
        const debtByType =
            byType.size > 0
                ? Array.from(byType.entries()).map(([name, value]) => ({ name, value }))
                : [{ name: 'No active debt', value: 0 }];
        return {
            metrics: {
                totalDebtSar: totalDebt,
                totalReceivableSar: totalReceivable,
                netPositionSar: netPosition,
                debtToAssetPct: debtToAssetRatio,
                liquidCashSar: liquidCheckingSavingsSar,
                liquidityRatio: liquidityRatioVal,
                debtServicePct: debtServicePct,
                debtStressScore: debtStress?.score??0,
                debtByType,
                activeDebtCount: activeDebtsOnly.length,
            },
        };
    }, [
        allDebts,
        totalDebt,
        totalReceivable,
        netPosition,
        debtToAssetRatio,
        liquidCheckingSavingsSar,
        liquidityRatioVal,
        debtServicePct,
        debtStress?.score,
    ]);

    const handleOpenModal = (liability: Liability | null = null) => {
        setLiabilityToEdit(liability);
        setIsModalOpen(true);
    };

    const handleSaveLiability = (liability: Liability) => {
        if (liabilityIds.has(liability.id)) {
            updateLiability(liability);
        } else if (liabilityToEdit && !liabilityIds.has(liability.id)) {
            setIsModalOpen(false);
            setLiabilityToEdit(null);
            return;
        } else {
            addLiability(liability, { confirmed: true });
        }
    };

    const handleMarkPaid = (liability: Liability) => {
        if (liabilityIds.has(liability.id)) {
            updateLiability({ ...liability, status: 'Paid' });
        }
    };

    if(maskSensitive)return <PageLayout title="Liabilities"><p role="status">Unmask private balances to view recorded liability references and terms.</p></PageLayout>;
    return (
        <PageLayout
            title="Liabilities"
            description="Track recorded liabilities and money owed back to you. Provider terms and source-qualified totals are distinct from recorded references. Mark as Paid to retain history."
            action={
                <div className="flex flex-wrap items-center gap-3">
                    <div className="flex items-center gap-2">
                        <label htmlFor="status-filter" className="text-sm font-medium text-gray-700">Show:</label>
                        <select
                            id="status-filter"
                            value={statusFilter}
                            onChange={e => setStatusFilter(e.target.value as StatusFilter)}
                            className="rounded-lg border border-gray-300 text-sm py-1.5 px-3 bg-white text-gray-700 focus:ring-2 focus:ring-primary focus:border-primary"
                        >
                            <option value="active">Active (unpaid)</option>
                            <option value="paid">Paid / Completed</option>
                            <option value="all">All</option>
                        </select>
                    </div>
                    <div className="flex flex-wrap gap-2">
                        <button type="button" onClick={() => handleOpenModal(null)} className="btn-primary inline-flex items-center gap-2">
                            <CreditCardIcon className="h-4 w-4" /> Add Liabilities
                        </button>
                    </div>
                </div>
            }
        >
            <div className="cards-grid grid w-full grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-4 items-stretch [&>*]:min-w-0">
                <Card title="Recorded debt" value={debtSourceHeld?'N/A — source held':formatCurrencyString(totalDebt, { inCurrency: 'SAR', digits: 2 })} indicatorColor="red" valueColor="text-red-700" icon={<CreditCardIcon className="h-5 w-5 text-red-600" />} tooltip="Unpaid debt in SAR equivalent. Matches Summary / net worth personal scope." />
                <Card title="Recorded receivables" value={debtSourceHeld?'N/A — source held':formatCurrencyString(totalReceivable, { inCurrency: 'SAR', digits: 2 })} indicatorColor="green" valueColor="text-emerald-700" icon={<BanknotesIcon className="h-5 w-5 text-emerald-600" />} tooltip="Money others owe you (active receivables), same basis as manual entries." />
                <Card
                    title="Net position"
                    value={debtSourceHeld?'N/A — source held':formatCurrencyString(netPosition, { inCurrency: 'SAR', digits: 2 })}
                    indicatorColor={netPosition >= 0 ? 'green' : 'red'}
                    valueColor={netPosition >= 0 ? 'text-emerald-700' : 'text-red-700'}
                    icon={<BanknotesIcon className={`h-5 w-5 ${netPosition >= 0 ? 'text-emerald-600' : 'text-red-600'}`} />}
                    tooltip="Receivables minus debt. Positive means you are owed more than you owe."
                />
                <Card
                    title="Debt vs assets"
                    value={debtSourceHeld?'N/A — source held':`${debtToAssetRatio.toFixed(2)}%`}
                    tooltip="Total debt ÷ personal total assets (SAR, from net worth engine)."
                    indicatorColor={debtToAssetRatio > 50 ? 'red' : debtToAssetRatio > 25 ? 'yellow' : 'green'}
                    valueColor={debtToAssetRatio > 50 ? 'text-red-700' : debtToAssetRatio > 25 ? 'text-amber-700' : 'text-green-700'}
                    icon={
                        <CreditCardIcon
                            className={`h-5 w-5 ${
                                debtToAssetRatio > 50 ? 'text-red-600' : debtToAssetRatio > 25 ? 'text-amber-600' : 'text-emerald-600'
                            }`}
                        />
                    }
                />
                <Card
                    title="Cash vs debt"
                    value={liquidityRatioVal != null ? liquidityRatioVal.toFixed(2) : '—'}
                    tooltip={
                        liquidityRatioVal != null
                            ? 'Checking + savings (SAR eq.) ÷ total debt. Higher = more liquid cash per unit of debt.'
                            : 'No active debt. This ratio is liquid cash ÷ debt once you record money you owe.'
                    }
                    indicatorColor={
                        liquidityRatioVal == null ? 'green' : liquidityRatioVal >= 0.5 ? 'green' : liquidityRatioVal >= 0.2 ? 'yellow' : 'red'
                    }
                    valueColor={
                        liquidityRatioVal == null ? 'text-slate-600' : liquidityRatioVal >= 0.5 ? 'text-emerald-700' : liquidityRatioVal >= 0.2 ? 'text-amber-700' : 'text-red-700'
                    }
                    icon={
                        <HomeIcon
                            className={`h-5 w-5 ${
                                liquidityRatioVal == null
                                    ? 'text-slate-600'
                                    : liquidityRatioVal >= 0.5
                                      ? 'text-emerald-600'
                                      : liquidityRatioVal >= 0.2
                                        ? 'text-amber-600'
                                        : 'text-red-600'
                            }`}
                        />
                    }
                />
                <Card
                    title="Debt service"
                    value={debtServicePct != null ? `${debtServicePct.toFixed(1)}%` : '—'}
                    tooltip="Recorded minimum monthly payments over observed gross income, only when complete terms and comparable source evidence are available; not an inferred payment."
                    indicatorColor={
                        debtServicePct == null ? 'yellow' : debtServicePct > 40 ? 'red' : debtServicePct > 25 ? 'yellow' : 'green'
                    }
                    valueColor={
                        debtServicePct == null ? 'text-amber-700' : debtServicePct > 40 ? 'text-red-700' : debtServicePct > 25 ? 'text-amber-700' : 'text-slate-700'
                    }
                    icon={
                        <ShieldCheckIcon
                            className={`h-5 w-5 ${
                                debtServicePct == null
                                    ? 'text-amber-600'
                                    : debtServicePct > 40
                                      ? 'text-red-600'
                                      : debtServicePct > 25
                                        ? 'text-amber-600'
                                        : 'text-emerald-600'
                            }`}
                        />
                    }
                />
            </div>
            {liabilityValidationWarnings.length > 0 && (
                <SectionCard title="Liabilities validation checks" collapsible collapsibleSummary="Data quality and wiring checks" defaultExpanded>
                    <ul className="space-y-1 text-sm text-amber-800">
                        {liabilityValidationWarnings.slice(0, 8).map((w, i) => (
                            <li key={`lw-${i}`}>- {w}</li>
                        ))}
                    </ul>
                </SectionCard>
            )}

            {allDebts.filter((l) => (l.status ?? 'Active') === 'Active').length > 0 && (
                <SectionCard title="Debt intelligence" collapsible collapsibleSummary="Payoff order, stress">
                    <div className="grid grid-cols-1 md:grid-cols-2 gap-4">
                        <div>
                            <h4 className="font-semibold text-slate-800 mb-1">Payoff order (avalanche)</h4>
                            <p className="text-xs text-slate-500 mb-2">Prioritize highest effective rate first.</p>
                            {debtSourceHeld||!terms.complete?<p role="status" className="text-sm text-amber-900">Payoff order held; recorded APR and minimum payment are required for every active debt.</p>:<ol className="list-decimal list-inside text-sm text-slate-700 space-y-1">
                                {debtPayoffOrder.map((id) => {
                                    const liab = allDebts.find((l) => l.id === id);
                                    return liab ? <li key={id}>{liab.name}</li> : null;
                                })}
                            </ol>}
                        </div>
                        <div>
                            <h4 className="font-semibold text-slate-800 mb-1">Debt stress</h4>
                            <p className="text-xs text-slate-500 mb-2">Payment coverage and pressure.</p>
                            {debtStress?<><p className="text-lg font-bold text-slate-900">{debtStress.score} / 100</p><p className="text-sm text-slate-600">{debtStress.label} · Recorded payment-to-income: {(debtStress.paymentToIncomeRatio * 100).toFixed(1)}%</p></>:<p role="status" className="text-sm text-amber-900">Debt stress unavailable without complete recorded terms, income evidence and verified liquidity.</p>}
                        </div>
                    </div>
                </SectionCard>
            )}

            <SectionCard title="What I Owe" collapsible collapsibleSummary="Debts" defaultExpanded>
                <p className="text-sm text-gray-500 mb-4">Loans, mortgages, and credit card debt. Link each Credit Card liability to its Credit account (Accounts) so balances stay reconciled; unlinked credit accounts with debt still appear here.
                    {setActivePage ? (
                        <> Apply card cashback as a liability reduction via <button type="button" className="text-primary font-medium hover:underline" onClick={() => setActivePage('Rewards')}>Rewards → statement credit</button> (never Income).</>
                    ) : null}
                </p>
                {debts.length === 0 ? (
                    <p className="text-center text-gray-500 py-8">No debts recorded. Add a liability or link a credit account with a negative balance.</p>
                ) : (
                    <div className="cards-grid grid grid-cols-1 md:grid-cols-2 xl:grid-cols-3">
                        {debts.map(liab => {
                            const linkedAccountId =
                                (liab as Liability & { accountId?: string }).accountId ??
                                (liab as { account_id?: string }).account_id ??
                                // Synthetic Credit Card rows from unlinked Credit accounts use account id as row id.
                                (liab.type === 'Credit Card' && !liabilityIds.has(liab.id) ? liab.id : undefined);
                            return (
                            <DebtCard
                                key={liab.id}
                                liability={liab}
                                onEdit={l => handleOpenModal(l)}
                                onRestate={canRestate && liabilityIds.has(liab.id) ? (l) => setRestateLiability(l) : undefined}
                                onMarkPaid={handleMarkPaid}
                                canMarkPaid={liabilityIds.has(liab.id)}
                                canEdit={liabilityIds.has(liab.id)}
                                onGoToAccounts={setActivePage ? () => setActivePage('Accounts') : undefined}
                                onPayCard={
                                    liab.type === 'Credit Card' && linkedAccountId && triggerPageAction
                                        ? () => triggerPageAction('Accounts', `open-pay-card:${linkedAccountId}:full`)
                                        : liab.type === 'Credit Card' && setActivePage
                                          ? () => setActivePage('Accounts')
                                          : undefined
                                }
                                goalName={liab.goalId ? goalNameById.get(liab.goalId) ?? null : null}
                            />
                            );
                        })}
                    </div>
                )}
            </SectionCard>

            <SectionCard title="What I'm Owed" collapsible collapsibleSummary="Receivables">
                <p className="text-sm text-gray-500 mb-4">Money others owe you—personal loans you gave, outstanding invoices, or money friends/family will repay. Add and track receivables here.</p>
                {receivables.length === 0 ? (
                    <p className="text-center text-gray-500 py-8">No receivables in this group. Switch filter to Paid/All to review historical items, or add an entry.</p>
                ) : (
                    <div className="cards-grid grid grid-cols-1 md:grid-cols-2 xl:grid-cols-3">
                        {receivables.map(liab => (
                            <ReceivableCard
                              key={liab.id}
                              liability={liab}
                              onEdit={l => handleOpenModal(l)}
                              onRestate={canRestate && liabilityIds.has(liab.id) ? (l) => setRestateLiability(l) : undefined}
                              onMarkPaid={handleMarkPaid}
                              canMarkPaid={liabilityIds.has(liab.id)}
                              canEdit={liabilityIds.has(liab.id)}
                              goalName={liab.goalId ? goalNameById.get(liab.goalId) ?? null : null}
                            />
                        ))}
                    </div>
                )}
            </SectionCard>

            {debtStress!==null&&<AIAdvisor
                pageContext="liabilities"
                contextData={liabilitiesAiContext}
                title="Liabilities AI Advisor"
                subtitle="Debt load, receivables, and payoff context. After insights load, use English / العربية to read in Arabic."
                buttonLabel="Get AI Liabilities Insights"
            />}

            <LiabilityModal
                isOpen={isModalOpen}
                onClose={() => setIsModalOpen(false)}
                onSave={handleSaveLiability}
                liabilityToEdit={liabilityToEdit}
                goals={(data?.goals ?? []).map((g) => ({ id: g.id, name: g.name }))}
                creditAccounts={(data?.accounts ?? []).filter((a) => a.type === 'Credit')}
            />
            <RevaluationModal
                isOpen={!!restateLiability}
                onClose={() => setRestateLiability(null)}
                title="Liability principal restatement"
                entityType="liability"
                entityId={restateLiability?.id ?? ''}
                entityLabel={restateLiability?.name ?? ''}
                beforeValue={Math.abs(Number(restateLiability?.amount ?? 0))}
                onApply={async ({ entityId, actualValue, reason }) => {
                    // Signed storage: debts negative, receivables positive.
                    const signed =
                        restateLiability?.type === 'Receivable' ? Math.abs(actualValue) : -Math.abs(actualValue);
                    const result = await applyReconciliationAdjustment({
                        mechanism: 'liability_restatement',
                        entityType: 'liability',
                        entityId,
                        actualValue: signed,
                        reason,
                    });
                    if (!result.ok) throw new Error(result.error || 'Restatement failed');
                    toast('Liability restated.', 'success');
                }}
            />
        </PageLayout>
    );
};

export default Liabilities;
