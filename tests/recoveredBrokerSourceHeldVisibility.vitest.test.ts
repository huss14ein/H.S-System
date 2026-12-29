import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
describe('recovered broker source visibility', ()=>{
  it('keeps independently reviewed historical source visible in the held global summary branch', ()=>{
    const file=readFileSync('pages/Investments.tsx','utf8');
    const branch=file.match(/if \(sourceRecoveryHeld\(sourceRecovery\)\|\|hasUnverifiedInvestmentScope\(data\)\|\|exceptionalHeld\|\|hasOriginalRefundAccounting\(data\)\) return[^\n]+/)?.[0];
    expect(branch).toContain('Reconciliation held');
    expect(branch).toContain('consolidated ROI and daily P/L: N/A');
    expect(branch).toContain('<SourceNativeRecoveryPanel');
    expect(branch).toContain('<RecoveredBrokerNativeSourcePanel/>');
  });
});
