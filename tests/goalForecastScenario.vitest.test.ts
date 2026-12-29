import {describe,it,expect} from 'vitest';
import {projectGoalForecastScenario,type GoalForecastScenario} from '../services/goalForecastScenario';
const today='2026-12-30';
const base:GoalForecastScenario={asOf:'2026-12-29',target:'2000',initial:'1000',monthly:'100',annualExtra:'300',extraMonth:'1',horizonYears:'1',annualReturnPercent:'0'};
describe('source-held independent goal forecast',()=>{
 it('separates actual unknown baseline from scenario, adds yearly extra once at selected month end',()=>{const r=projectGoalForecastScenario(base,today);expect(r.cases[0]).toMatchObject({reached:'2027-07-31',balance12:'2500.00',endBalance:'2500.00',totalContributions:'1500.00',assumedReturn:'0.00'});expect(r.cases[1].endBalance).toBe('2500.00');});
 it('explicit return assumptions change only hypothetical outcome',()=>{const r=projectGoalForecastScenario({...base,annualReturnPercent:'10'},today);expect(Number(r.cases[1].endBalance)).toBeGreaterThan(2500);expect(r.cases[0].endBalance).toBe('2500.00');});
 it('rejects impossible dates, blanks and invalid return',()=>{for(const p of [{asOf:'2026-12-31'},{target:''},{annualReturnPercent:'-100'},{extraMonth:'13'},{initial:'-1'}])expect(projectGoalForecastScenario({...base,...p},today).cases).toEqual([]);});
});
