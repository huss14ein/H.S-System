import React from 'react';
import type { QuotesPriceSource } from '../../context/MarketDataContext';
import { useQuoteRefreshCooldownMs } from '../../hooks/useQuoteRefreshCooldown';
import { shouldPromptForLiveQuoteRefresh } from '../../services/quoteSessionStatus';

type Props = {
  quotesPriceSource: QuotesPriceSource;
  lastUpdated: Date | null;
};

/** Shown on Investments when quotes are simulated/cached or rate-limited. */
const InvestmentsQuoteStatusBanner: React.FC<Props> = ({ quotesPriceSource, lastUpdated }) => {
  const cooldownMs = useQuoteRefreshCooldownMs();
  const needsRefresh = shouldPromptForLiveQuoteRefresh(quotesPriceSource);


  return (
    <div
      className="mb-4 rounded-xl border border-slate-200 bg-slate-50 px-4 py-3 text-sm text-slate-800"
      role="status"
    >
      {needsRefresh && (
        <p>
          <strong>
            {quotesPriceSource === 'cached' ? 'Prices are from your saved cache' : 'No verified quote source available'}
          </strong>{' '}
          — use <strong>Refresh prices</strong> in the header or <strong>Sync quotes</strong> on a portfolio
          (manual-fund portfolios are skipped) to request provider retrieval. No current mark is assumed.
        </p>
      )}
      {cooldownMs > 0 && (
        <p className={needsRefresh ? 'mt-1 text-amber-800' : 'text-amber-800'}>
          Quote refresh paused ~{Math.ceil(cooldownMs / 1000)}s after rate limit — only previously saved dated marks may remain visible.
        </p>
      )}
      <p className="mt-1 text-xs text-slate-600">A provider refresh is not proof of market trade time. Cached or undated prices are not actionable alerts. Dated manual valuations remain separate.</p>
      {lastUpdated && (
        <p className="mt-1 text-xs text-slate-500">Last quote retrieval: {lastUpdated.toLocaleString()}</p>
      )}
    </div>
  );
};

export default React.memo(InvestmentsQuoteStatusBanner);
