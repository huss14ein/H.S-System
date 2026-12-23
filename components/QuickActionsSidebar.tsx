import React, { useState, useMemo, useRef, useEffect } from 'react';
import { Page } from '../types';
import { useSelfLearning } from '../context/SelfLearningContext';
import { PlusIcon } from './icons/PlusIcon';
import { CreditCardIcon } from './icons/CreditCardIcon';
import { BuildingLibraryIcon } from './icons/BuildingLibraryIcon';
import { ArrowTrendingUpIcon } from './icons/ArrowTrendingUpIcon';
import { BookOpenIcon } from './icons/BookOpenIcon';
import { ArrowsRightLeftIcon } from './icons/ArrowsRightLeftIcon';

interface QuickActionsSidebarProps {
    onAction: (page: Page, action: string) => void;
}

const BASE_ACTIONS = [
    { name: 'Add Transaction', icon: CreditCardIcon, page: 'Transactions' as Page, action: 'open-transaction-modal', actionId: 'add-transaction' },
    { name: 'Transfer between accounts', icon: ArrowsRightLeftIcon, page: 'Accounts' as Page, action: 'open-transfer-modal', actionId: 'open-transfer' },
    { name: 'Add Asset', icon: BuildingLibraryIcon, page: 'Assets' as Page, action: 'open-asset-modal', actionId: 'add-asset' },
    { name: 'Log a Trade', icon: ArrowTrendingUpIcon, page: 'Investments' as Page, action: 'open-trade-modal', actionId: 'log-trade' },
    { name: 'Notes & ideas', icon: BookOpenIcon, page: 'Engines & Tools' as Page, action: 'openJournal', actionId: 'notes-ideas' },
];

const QuickActionsSidebar: React.FC<QuickActionsSidebarProps> = ({ onAction }) => {
    const [isOpen, setIsOpen] = useState(false);
    const toggleRef = useRef<HTMLButtonElement>(null);
    const menuRef = useRef<HTMLDivElement>(null);
    useEffect(() => {if(isOpen) menuRef.current?.querySelector("button")?.focus();}, [isOpen]);
    const { getTopActions, trackAction } = useSelfLearning();

    const actions = useMemo(() => {
        const top = getTopActions(undefined, 10);
        if (top.length === 0) return BASE_ACTIONS;
        return [...BASE_ACTIONS].sort((a, b) => {
            const aRank = top.findIndex(t => t.actionId === a.actionId);
            const bRank = top.findIndex(t => t.actionId === b.actionId);
            if (aRank === -1 && bRank === -1) return 0;
            if (aRank === -1) return 1;
            if (bRank === -1) return -1;
            return aRank - bRank;
        });
    }, [getTopActions]);

    const handleActionClick = (page: Page, action: string, actionId: string) => {
        trackAction(actionId, page);
        onAction(page, action);
        setIsOpen(false);
    };

    return (
        <div className="fixed bottom-4 right-4 sm:bottom-6 sm:right-6 z-20 flex flex-col items-end gap-2 max-w-[calc(100vw-2rem)]" onKeyDown={e => {
            if (isOpen && e.key === 'Escape') { e.stopPropagation(); setIsOpen(false); toggleRef.current?.focus(); }
        }}>
            {isOpen && <div ref={menuRef} id="quick-actions-menu" role="group" aria-label="Quick actions" className="flex flex-col items-end gap-2 max-w-full rounded-xl bg-white p-2 ring-1 ring-slate-200 shadow-lg">
                {actions.map(action => (
                    <button
                        type="button"
                        key={action.name}
                        onClick={() => handleActionClick(action.page, action.action, action.actionId)}
                        className="flex items-center gap-3 rounded-lg px-3 py-2 text-sm font-medium text-slate-700 hover:bg-primary/10 focus-visible:ring-2 focus-visible:ring-primary min-h-[44px] w-full text-left"
                    >
                        <action.icon aria-hidden="true" className="h-5 w-5 shrink-0 text-primary" />
                        <span className="min-w-0 break-words">{action.name}</span>
                    </button>
                ))}
            </div>}
            <button
                type="button"
                ref={toggleRef}
                onClick={() => setIsOpen(!isOpen)}
                aria-label={isOpen ? 'Close quick actions' : 'Open quick actions'}
                aria-expanded={isOpen}
                aria-controls={isOpen ? 'quick-actions-menu' : undefined}
                className="w-14 h-14 sm:w-16 sm:h-16 bg-primary text-white rounded-full shadow-lg flex items-center justify-center focus:outline-none focus:ring-2 focus:ring-primary focus:ring-offset-2 hover:bg-secondary transition-transform duration-300 ease-in-out"
                style={{ transform: isOpen ? 'rotate(45deg)' : 'rotate(0)' }}
            >
                <PlusIcon aria-hidden="true" className="h-7 w-7 sm:h-8 sm:w-8" />
            </button>
        </div>
    );
};

export default QuickActionsSidebar;