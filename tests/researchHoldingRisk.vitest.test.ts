import {describe,it,expect} from 'vitest';
import {assessResearchHoldingRisk,type HoldingRiskInput} from '../services/researchHoldingRisk';
const x:HoldingRiskInput={currency:'USD',quantity:'10',average:'20',scenarioPrice:'10',proposedQuantity:'2',proposedPrice:'10',fees:'1',stressDeclinePercent:'25',otherEquities:'300',discretionarySar:'1000',protectedHouseSar:'950',nativeToSar:'3.75',fxDate:'2026-12-25',asOf:'2026-12-25',source:'Synthetic quote and account scenario'};
describe('holding risk decision simulation',()=>{
 it('shows average reduction and concentration increase with fee and protected shortfall',()=>{const r=assessResearchHoldingRisk(x,'2026-12-29');expect(r).toMatchObject({cost:'21.0000',newAverage:'18.4167',weights:{before:'25.00',after:'28.57'},stressPrice:'7.5000',stressMarkLoss:'30.0000',stressBasisPnL:'-131.0000',houseImpact:{purchaseSar:'78.7500',cashAfterSar:'921.2500',bufferShortfallSar:'28.7500',preservesProtectedHouse:false}});});
 it('holds unavailable other equities and FX date separately',()=>expect(assessResearchHoldingRisk({...x,otherEquities:'',fxDate:'2026-12-24'},'2026-12-29')).toMatchObject({weights:null,houseImpact:null}));
 it('rejects negative fees, fractional shares, >100% scenario, missing source',()=>{for(const patch of [{fees:'-1'},{quantity:'1.5'},{stressDeclinePercent:'101'},{source:''}])expect(assessResearchHoldingRisk({...x,...patch},'2026-12-29')).toHaveProperty('error');});
});
