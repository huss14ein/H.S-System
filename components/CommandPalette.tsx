import React, { useState, useEffect, useMemo, useContext } from 'react';
import { NAVIGATION_ITEMS, PAGE_DISPLAY_NAMES, INVESTMENT_SUB_NAV_ITEMS } from '../constants';
import { Page } from '../types';
import {useConsolidatedSourceHold} from './SourceInvestmentAuthorityPanel';
import {usePrivacyMask} from '../context/PrivacyContext';
import { DataContext } from '../context/DataContext';
import { AuthContext } from '../context/AuthContext';
import { useCurrency } from '../context/CurrencyContext';
import { useCanonicalSimulatedPrices, useExtendedCanonicalMetrics } from '../hooks/useCanonicalFinancialMetrics';
import { supabase } from '../services/supabaseClient';
import { captureNetWorthSnapshotFromHeadline } from '../services/netWorthSnapshotExtended';
import { buildReviewPack, downloadReviewPackMarkdown } from '../services/reviewPack';
import { sendReviewPackEmail } from '../services/reviewPackEmail';
import { toast } from '../context/ToastContext';
import { computeCanonicalFinancialMetrics } from '../services/canonicalFinancialMetrics';
import { useSelfLearning } from '../context/SelfLearningContext';
import { MagnifyingGlassIcon } from './icons/MagnifyingGlassIcon';
import { HeadsetIcon } from './icons/HeadsetIcon';
import { ArrowDownTrayIcon } from './icons/ArrowDownTrayIcon';

interface CommandPaletteProps {
    isOpen: boolean;
    setIsOpen: (isOpen: boolean) => void;
    setActivePage: (page: Page) => void;
    triggerPageAction?: (page: Page, action: string) => void;
    onOpenLiveAdvisor?: () => void;
    onOpenPeriodFinancialReport?: () => void;
}

const CommandPalette: React.FC<CommandPaletteProps> = (props) => {
    if (!props.isOpen) return null;
    return <CommandPalettePanel {...props} />;
};

const CommandPalettePanel: React.FC<CommandPaletteProps> = ({ isOpen, setIsOpen, setActivePage, triggerPageAction, onOpenLiveAdvisor, onOpenPeriodFinancialReport }) => {
    const [query, setQuery] = useState('');
    const [selectedIndex, setSelectedIndex] = useState(0);
    const { data, getAvailableCashForAccount } = useContext(DataContext)!;
    const auth = useContext(AuthContext);
    const {held:sourceHeld}=useConsolidatedSourceHold();
    const {maskSensitive}=usePrivacyMask();
    const aggregateHeld=sourceHeld||!auth?.isAdmin||maskSensitive||!data||data.accounts.some(a=>a.currency!=='SAR');
    const { exchangeRate } = useCurrency();
    const simulatedPrices = useCanonicalSimulatedPrices();
    const { headline, extendedReady } = useExtendedCanonicalMetrics();
    const { getTopPages, trackAction } = useSelfLearning();
    const topPages = getTopPages(5);

    const commands = useMemo(() => {
        const navItems = [...NAVIGATION_ITEMS];
        if (topPages.length > 0) {
            navItems.sort((a, b) => {
                const aRank = topPages.findIndex(t => t.page === a.name);
                const bRank = topPages.findIndex(t => t.page === b.name);
                if (aRank === -1 && bRank === -1) return 0;
                if (aRank === -1) return 1;
                if (bRank === -1) return -1;
                return aRank - bRank;
            });
        }
        const nav = navItems.map(item => ({
            name: `Go to ${PAGE_DISPLAY_NAMES[item.name] ?? item.name}`,
            action: () => {
                trackAction(`go-to-${item.name}`, item.name);
                setActivePage(item.name);
                setIsOpen(false);
            },
            icon: item.icon,
        }));
        const subPages: { name: string; action: () => void; icon: React.FC<React.SVGProps<SVGSVGElement>> }[] = [];
        if (triggerPageAction) {
            subPages.push({
                name: 'Open My tasks (Notifications)',
                action: () => {
                    trackAction('open-tasks', 'Notifications');
                    triggerPageAction('Notifications', 'notifications-tab:tasks');
                    setIsOpen(false);
                },
                icon: NAVIGATION_ITEMS.find((i) => i.name === 'Notifications')!.icon,
            });
            subPages.push({ name: 'Go to Safety & rules', action: () => { trackAction('safety-rules', 'Engines & Tools'); triggerPageAction('Engines & Tools', 'openRiskTradingHub'); setIsOpen(false); }, icon: NAVIGATION_ITEMS.find(i => i.name === 'Engines & Tools')!.icon });
            subPages.push({ name: 'Go to Sell priority', action: () => { trackAction('liquidation', 'Engines & Tools'); triggerPageAction('Engines & Tools', 'openLiquidation'); setIsOpen(false); }, icon: NAVIGATION_ITEMS.find(i => i.name === 'Engines & Tools')!.icon });
            subPages.push({ name: 'Go to Notes & ideas', action: () => { trackAction('journal', 'Engines & Tools'); triggerPageAction('Engines & Tools', 'openJournal'); setIsOpen(false); }, icon: NAVIGATION_ITEMS.find(i => i.name === 'Engines & Tools')!.icon });
            INVESTMENT_SUB_NAV_ITEMS.forEach((item) => {
                subPages.push({
                    name: `Go to Investments → ${PAGE_DISPLAY_NAMES[item.name] ?? item.name}`,
                    action: () => {
                        trackAction(`go-to-inv-${item.name}`, 'Investments');
                        triggerPageAction('Investments', `investment-tab:${item.name}`);
                        setIsOpen(false);
                    },
                    icon: item.icon,
                });
            });
            subPages.push({
                name: 'Import dividends from broker SMS',
                action: () => {
                    trackAction('focus-dividend-sms', 'Investments');
                    triggerPageAction('Investments', 'focus-dividend-sms');
                    setIsOpen(false);
                },
                icon: INVESTMENT_SUB_NAV_ITEMS.find((i) => i.name === 'Dividend Tracker')!.icon,
            });
            subPages.push({
                name: 'Open salary invest rate (Dashboard)',
                action: () => {
                    trackAction('salary-invest-dashboard', 'Dashboard');
                    triggerPageAction('Dashboard', 'focus-salary-invest');
                    setIsOpen(false);
                },
                icon: NAVIGATION_ITEMS.find((i) => i.name === 'Dashboard')!.icon,
            });
            subPages.push({
                name: 'Open funded not deployed (Investments)',
                action: () => {
                    trackAction('salary-invest-investments', 'Investments');
                    triggerPageAction('Investments', 'focus-salary-invest');
                    setIsOpen(false);
                },
                icon: NAVIGATION_ITEMS.find((i) => i.name === 'Investments')!.icon,
            });
            subPages.push({
                name: 'Open holdings quantity integrity',
                action: () => {
                    trackAction('focus-holdings-integrity', 'Investments');
                    triggerPageAction('Investments', 'focus-holdings-integrity');
                    setIsOpen(false);
                },
                icon: NAVIGATION_ITEMS.find((i) => i.name === 'Investments')!.icon,
            });
            subPages.push({
                name: 'Open recovery plan decisions',
                action: () => {
                    trackAction('focus-recovery-decision', 'Investments');
                    triggerPageAction('Investments', 'focus-recovery-decision');
                    setIsOpen(false);
                },
                icon: INVESTMENT_SUB_NAV_ITEMS.find((i) => i.name === 'Recovery Plan')!.icon,
            });
            subPages.push({
                name: 'Open investment ROI (Dashboard)',
                action: () => {
                    trackAction('focus-investment-roi', 'Dashboard');
                    triggerPageAction('Dashboard', 'focus-investment-roi');
                    setIsOpen(false);
                },
                icon: NAVIGATION_ITEMS.find((i) => i.name === 'Dashboard')!.icon,
            });
            subPages.push({
                name: 'Open salary investing targets (Settings)',
                action: () => {
                    trackAction('salary-invest-settings', 'Settings');
                    triggerPageAction('Settings', 'focus-salary-investing');
                    setIsOpen(false);
                },
                icon: NAVIGATION_ITEMS.find((i) => i.name === 'Settings')!.icon,
            });
            subPages.push({
                name: 'Review realized P/L (verification pending)',
                action: () => {
                    trackAction('sync-realized-pnl', 'Investments');
                    triggerPageAction('Investments', 'sync-realized-pnl');
                    setIsOpen(false);
                },
                icon: INVESTMENT_SUB_NAV_ITEMS.find((i) => i.name === 'Watchlist')!.icon,
            });
        }
        subPages.push({
            name: 'Paste bank SMS transactions',
            action: () => {
                trackAction('focus-sms-tab', 'Statement Upload');
                if (triggerPageAction) triggerPageAction('Statement Upload', 'focus-sms-tab');
                else setActivePage('Statement Upload');
                setIsOpen(false);
            },
            icon: ArrowDownTrayIcon,
        });
        const quick: { name: string; action: () => void; icon: React.FC<React.SVGProps<SVGSVGElement>> }[] = [];
        if (onOpenLiveAdvisor) {
            quick.push({ name: 'Open AI Advisor', action: () => { trackAction('open-advisor', 'Dashboard'); onOpenLiveAdvisor(); setIsOpen(false); }, icon: HeadsetIcon });
        }
        if (onOpenPeriodFinancialReport) {
            quick.push({
                name: 'Period Financial Report (Print / PDF)',
                action: () => {
                    trackAction('open-period-financial-report', 'Settings');
                    onOpenPeriodFinancialReport();
                    setIsOpen(false);
                },
                icon: ArrowDownTrayIcon,
            });
        }
        quick.push({
            name: 'Capture net worth snapshot',
            action: () => {
                if (aggregateHeld || !data) { toast('Snapshot unavailable: source coverage, currency or privacy scope is held.','info');setIsOpen(false);return; }
                if (!extendedReady) {
                    toast('Workspace metrics are still syncing — try again in a moment.', 'info');
                    setIsOpen(false);
                    return;
                }
                const snap = captureNetWorthSnapshotFromHeadline(
                    headline,
                    data,
                    supabase && auth?.user?.id ? { supabase, userId: auth.user.id } : null,
                );
                if (snap) toast('Net worth snapshot saved.', 'success');
                else toast('Could not save snapshot — buckets did not reconcile with headline net worth.', 'error');
                trackAction('capture-nw-snapshot', 'CommandPalette');
                setIsOpen(false);
            },
            icon: ArrowDownTrayIcon,
        });
        quick.push({
            name: 'Export review pack (Markdown)',
            action: () => {
                if (aggregateHeld || !data) { toast('Combined review pack unavailable. Open the recorded native evidence report instead.','info');setIsOpen(false);return; }
                const model = computeCanonicalFinancialMetrics({
                    data,
                    exchangeRate,
                    getAvailableCashForAccount,
                    simulatedPrices,
                }).wealthSummary;
                const fm = model?.financialMetricsWithEf;
                const surplus = Math.max(0, (fm?.monthlyIncome ?? 0) - (fm?.monthlyExpenses ?? 0));
                const pack = buildReviewPack(data, exchangeRate, getAvailableCashForAccount, surplus, simulatedPrices);
                downloadReviewPackMarkdown(pack.markdown);
                trackAction('export-review-pack', 'CommandPalette');
                setIsOpen(false);
            },
            icon: ArrowDownTrayIcon,
        });
        quick.push({
            name: 'Email review pack',
            action: () => {
                if (aggregateHeld || !data) { toast('Combined review pack unavailable. Open the recorded native evidence report instead.','info');setIsOpen(false);return; }
                const model = computeCanonicalFinancialMetrics({
                    data,
                    exchangeRate,
                    getAvailableCashForAccount,
                    simulatedPrices,
                }).wealthSummary;
                const fm = model?.financialMetricsWithEf;
                const surplus = Math.max(0, (fm?.monthlyIncome ?? 0) - (fm?.monthlyExpenses ?? 0));
                const pack = buildReviewPack(data, exchangeRate, getAvailableCashForAccount, surplus, simulatedPrices);
                void sendReviewPackEmail(pack.markdown).then((r) => {
                    if (r.ok) toast('Review pack emailed.', 'success');
                    else toast(r.error, 'error');
                });
                trackAction('email-review-pack', 'CommandPalette');
                setIsOpen(false);
            },
            icon: ArrowDownTrayIcon,
        });
        if (triggerPageAction) {
            quick.push({
                name: 'Reconcile account balance (audited delta)',
                action: () => {
                    trackAction('open-reconcile-balance', 'Accounts');
                    triggerPageAction('Accounts', 'open-reconcile-balance');
                    setIsOpen(false);
                },
                icon: NAVIGATION_ITEMS.find((i) => i.name === 'Accounts')!.icon,
            });
            quick.push({
                name: 'Pay credit card (full balance)',
                action: () => {
                    trackAction('open-pay-card', 'Accounts');
                    triggerPageAction('Accounts', 'open-pay-card');
                    setIsOpen(false);
                },
                icon: NAVIGATION_ITEMS.find((i) => i.name === 'Accounts')!.icon,
            });
            quick.push({
                name: 'Reconcile holding quantity',
                action: () => {
                    trackAction('open-reconcile-quantity', 'Investments');
                    // Prefer integrity / holding detail deep-links with an id; bare action opens guidance.
                    triggerPageAction('Investments', 'open-reconcile-quantity');
                    setIsOpen(false);
                },
                icon: NAVIGATION_ITEMS.find((i) => i.name === 'Investments')!.icon,
            });
            quick.push({
                name: 'Reconcile broker cash',
                action: () => {
                    trackAction('open-reconcile-broker-cash', 'Investments');
                    triggerPageAction('Investments', 'open-reconcile-broker-cash');
                    setIsOpen(false);
                },
                icon: NAVIGATION_ITEMS.find((i) => i.name === 'Investments')!.icon,
            });
            quick.push({
                name: 'Revalue physical asset',
                action: () => {
                    trackAction('open-revalue', 'Assets');
                    triggerPageAction('Assets', 'open-revalue');
                    setIsOpen(false);
                },
                icon: NAVIGATION_ITEMS.find((i) => i.name === 'Assets')!.icon,
            });
            quick.push({
                name: 'Restate liability / receivable',
                action: () => {
                    trackAction('open-restate', 'Liabilities');
                    triggerPageAction('Liabilities', 'open-restate');
                    setIsOpen(false);
                },
                icon: NAVIGATION_ITEMS.find((i) => i.name === 'Liabilities')!.icon,
            });
            quick.push({
                name: 'Earn rewards points',
                action: () => {
                    trackAction('open-earn', 'Rewards');
                    triggerPageAction('Rewards', 'open-earn');
                    setIsOpen(false);
                },
                icon: NAVIGATION_ITEMS.find((i) => i.name === 'Rewards')!.icon,
            });
            quick.push({
                name: 'Redeem rewards',
                action: () => {
                    trackAction('open-redeem', 'Rewards');
                    triggerPageAction('Rewards', 'open-redeem');
                    setIsOpen(false);
                },
                icon: NAVIGATION_ITEMS.find((i) => i.name === 'Rewards')!.icon,
            });
            quick.push({
                name: 'Rewards expiring soon',
                action: () => {
                    trackAction('open-rewards-expire', 'Rewards');
                    triggerPageAction('Rewards', 'open-rewards-expire');
                    setIsOpen(false);
                },
                icon: NAVIGATION_ITEMS.find((i) => i.name === 'Rewards')!.icon,
            });
            quick.push({
                name: 'Review budget overspend / reallocation',
                action: () => {
                    trackAction('budgets-advance', 'Budgets');
                    triggerPageAction('Budgets', 'budgets-advance-from-next-month');
                    setIsOpen(false);
                },
                icon: NAVIGATION_ITEMS.find((i) => i.name === 'Budgets')!.icon,
            });
        }
        quick.push({
            name: 'Open reconciliation audit log (System Health)',
            action: () => {
                trackAction('open-reconciliation-audit', 'System Health');
                setActivePage('System & APIs Health');
                if (typeof window !== 'undefined') window.location.hash = 'reconciliation-audit-log';
                setIsOpen(false);
            },
            icon: NAVIGATION_ITEMS.find((i) => i.name === 'System & APIs Health')!.icon,
        });
        quick.push({
            name: 'Open data reconciliation (System Health)',
            action: () => {
                trackAction('open-reconciliation', 'System Health');
                setActivePage('System & APIs Health');
                setIsOpen(false);
            },
            icon: NAVIGATION_ITEMS.find((i) => i.name === 'System & APIs Health')!.icon,
        });
        quick.push({
            name: 'Export my data (backup)',
            action: () => {
                trackAction('export-backup', 'Dashboard');
                if(!auth?.isAdmin||maskSensitive){toast('Owner backup controls are unavailable in this role or privacy mode.','info');setIsOpen(false);return;}
                toast('General backup restore unavailable; recorded reports are not recovery backups.','info');
                if(triggerPageAction)triggerPageAction('Settings','focus-backup');else setActivePage('Settings');
                setIsOpen(false);
            },
            icon: ArrowDownTrayIcon,
        });
        return [...quick, ...subPages, ...nav];
    }, [
        setActivePage,
        setIsOpen,
        triggerPageAction,
        onOpenLiveAdvisor,
        onOpenPeriodFinancialReport,
        data,
        topPages,
        trackAction,
        exchangeRate,
        getAvailableCashForAccount,
        auth?.user?.id,
        auth?.isAdmin,aggregateHeld,maskSensitive,extendedReady,headline,
        simulatedPrices,
    ]);

    const filteredCommands = useMemo(() => {
        if (!query) return commands;
        return commands.filter(command =>
            command.name.toLowerCase().includes(query.toLowerCase())
        );
    }, [query, commands]);
    
    // Effect to reset state when the palette is closed
    useEffect(() => {
        if (!isOpen) {
            setQuery('');
            setSelectedIndex(0);
        }
    }, [isOpen]);

    // Effect to reset selection when the query changes
    useEffect(() => {
        setSelectedIndex(0);
    }, [query]);

    useEffect(() => {
        const handleKeyDown = (event: KeyboardEvent) => {
            if (!isOpen) return;
            
            if (event.key === 'Escape') {
                setIsOpen(false);
            } else if (event.key === 'ArrowDown') {
                event.preventDefault();
                if (filteredCommands.length > 0) {
                    setSelectedIndex(prev => (prev + 1) % filteredCommands.length);
                }
            } else if (event.key === 'ArrowUp') {
                event.preventDefault();
                if (filteredCommands.length > 0) {
                    setSelectedIndex(prev => (prev - 1 + filteredCommands.length) % filteredCommands.length);
                }
            } else if (event.key === 'Enter') {
                event.preventDefault();
                if (filteredCommands[selectedIndex]) {
                    filteredCommands[selectedIndex].action();
                    setIsOpen(false);
                }
            }
        };

        window.addEventListener('keydown', handleKeyDown);
        return () => window.removeEventListener('keydown', handleKeyDown);
    }, [isOpen, filteredCommands, selectedIndex, setIsOpen]);


    if (!isOpen) return null;

    return (
        <div role="dialog" aria-label="Command palette" aria-modal="true" className="fixed inset-0 z-[100] flex items-start justify-center pt-16 sm:pt-24 bg-slate-900/20" onClick={() => setIsOpen(false)}>
            <div
                className="relative w-full max-w-xl bg-white rounded-lg shadow-2xl border"
                onClick={e => e.stopPropagation()}
            >
                <div className="flex items-center border-b p-2">
                    <MagnifyingGlassIcon className="h-5 w-5 text-gray-400 mx-2" />
                    <input
                        type="text"
                        placeholder="Search for pages or actions..."
                        className="w-full bg-transparent border-0 focus:ring-2 focus:ring-primary focus:outline-none rounded text-lg placeholder-gray-400"
                        value={query}
                        onChange={e => setQuery(e.target.value)}
                        autoFocus
                    />
                     <kbd className="ml-2 text-xs font-medium text-slate-400 border border-slate-200 rounded px-1.5 py-0.5 hidden sm:inline">ESC</kbd>
                </div>
                <p className="px-3 py-1.5 text-xs text-slate-500 border-t border-slate-100">Quick: Open AI Advisor · Export data · Go to any page</p>
                <ul className="max-h-80 overflow-y-auto p-2">
                    {filteredCommands.length > 0 ? (
                        filteredCommands.map((command, index) => (
                           <li key={command.name}>
                             <button type="button" onClick={()=>{command.action();setIsOpen(false);}}
                               className={`flex w-full text-left items-center space-x-3 p-3 rounded-lg cursor-pointer min-w-0 focus-visible:outline focus-visible:outline-2 focus-visible:outline-primary ${selectedIndex === index ? 'bg-primary text-white' : 'hover:bg-gray-100'}`}>
                               <command.icon className={`h-6 w-6 shrink-0 ${selectedIndex === index ? 'text-white' : 'text-gray-500'}`} aria-hidden/>
                               <span className="text-base break-words min-w-0">{command.name}</span>
                             </button>
                           </li>
                        ))
                    ) : (
                        <p className="text-center text-gray-500 p-4">No results found.</p>
                    )}
                </ul>
            </div>
        </div>
    );
};

export default CommandPalette;