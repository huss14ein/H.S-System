import React, {useState,useEffect,useId} from 'react';
import {usePrivacyMask} from '../context/PrivacyContext';
import { useFormatCurrency } from '../hooks/useFormatCurrency';
import type { TradeCurrency } from '../types';

type Props = {
    value: number;
    /** Amount is stored in this currency (e.g. SAR for portfolio KPIs). */
    inCurrency?: TradeCurrency;
    digits?: number;
    /** Color positive/negative (for P/L). */
    colorize?: boolean;
    /** Match Card metric sizes. */
    size?: '2xl' | 'xl' | 'lg' | 'base';
    /** Default extrabold; use bold for dense platform metric grids. */
    weight?: 'bold' | 'extrabold';
    className?: string;
};

/**
 * Primary amount in the book currency; the secondary-currency equivalent is keyboard/touch expandable.
 * Masked mode never exposes secondary values, including titles or accessible labels.
 */
const CurrencyDualDisplay: React.FC<Props> = ({
    value,
    inCurrency = 'SAR',
    digits = 2,
    colorize = false,
    size = '2xl',
    weight = 'extrabold',
    className = '',
}) => {
    const { formatCurrencyString, formatSecondaryEquivalent } = useFormatCurrency();
    const {maskSensitive} = usePrivacyMask();
    const [expanded,setExpanded] = useState(false);
    const equivalentId = useId();
    useEffect(()=>{if(maskSensitive)setExpanded(false);},[maskSensitive]);

    const primary = maskSensitive ? '••••' : formatCurrencyString(value, { inCurrency, digits });
    const secondary = maskSensitive ? null : formatSecondaryEquivalent(value, { inCurrency, digits });

    const sizeClass =
        size === '2xl'
            ? 'text-2xl'
            : size === 'xl'
              ? 'text-xl'
              : size === 'lg'
                ? 'text-lg'
                : 'text-base';

    const tone =
        !maskSensitive && colorize && value > 0
            ? 'text-emerald-700'
            : !maskSensitive && colorize && value < 0
              ? 'text-rose-700'
              : 'text-inherit';

    const valueClass = `${weight === 'bold' ? 'font-bold' : 'font-extrabold'} min-w-0 max-w-full tabular-nums [overflow-wrap:anywhere] ${sizeClass} ${tone}`;
    return (
        <span className={`inline-flex max-w-full min-w-0 items-baseline ${className}`}>
            {secondary ? (
                <span className="inline-flex flex-col items-start gap-1 min-w-0 max-w-full">
                    <button type="button"
                        className={`${valueClass} text-left underline decoration-dotted decoration-slate-300 underline-offset-2 focus-visible:ring-2 focus-visible:ring-primary rounded-sm`}
                        aria-label={`${primary}. ${expanded ? 'Hide' : 'Show'} currency equivalent`}
                        aria-expanded={expanded} aria-controls={expanded ? equivalentId : undefined}
                        onClick={(e)=>{e.stopPropagation();setExpanded(v=>!v);}}
                        onKeyDown={(e)=>{e.stopPropagation();if(e.key==='Escape')setExpanded(false);}}>
                        {primary}
                    </button>
                    {expanded && <span id={equivalentId} className="min-w-0 max-w-full text-xs text-slate-600 [overflow-wrap:anywhere] tabular-nums">{secondary}</span>}
                </span>
            ) : <span className={valueClass}>{primary}</span>}
        </span>
    );
};

export default CurrencyDualDisplay;
