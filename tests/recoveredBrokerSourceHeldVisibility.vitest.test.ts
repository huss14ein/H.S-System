import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
describe('recovered broker source visibility', ()=>{
  it('keeps independently reviewed historical source visible in the held global summary branch', ()=>{
    const file=readFileSync('pages/Investments.tsx','utf8');
    const start=file.indexOf('if (sourceRecoveryHeld(sourceRecovery)||hasUnverifiedInvestmentScope(data)||exceptionalHeld||hasOriginalRefundAccounting(data)) {');
    expect(start).toBeGreaterThan(-1);
    const branch=file.slice(start,file.indexOf('  }',file.indexOf('</div>;',start))+3);
    expect(branch).toContain('Reconciliation held');
    expect(branch).toContain('consolidated ROI and daily P/L: N/A');
    expect(branch).toContain('<SourceNativeRecoveryPanel');
    expect(branch).toContain('<RecoveredBrokerNativeSourcePanel/>');
    expect(branch).toContain("const overview = activeTab === 'Overview'");
    expect(branch).toContain("show('Portfolios','Execution History')");
  });
});
