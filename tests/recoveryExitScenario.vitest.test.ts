import {it,expect} from 'vitest';
import {recoveryExitScenario as run} from '../services/recoveryExitScenario';
const x={held:'10',average:'20',exitUnits:'3',fee:'0.01',targetProfit:'20',priceStep:'0.01',hypotheticalPrice:'20'};
it('rounds break even and desired after-fee return upward exactly',()=>{const r=run(x)!;expect(r.breakEven).toBe('20.01000000');expect(r.minimumTarget).toBe('24.01000000');expect(r.bookBasis).toBe('60.00000000');expect(r.hypotheticalNetGain).toBe('-0.01000000');expect(r.hypotheticalBreakEven).toBe(false);});
it('does not exceed owned quantity and allows fractional scenario only as explicit input',()=>{expect(run({...x,exitUnits:'10.01'})).toBeNull();expect(run({...x,exitUnits:'0.5',fee:'0.01',targetProfit:'0'})?.breakEven).toBe('20.02000000');});
it('actual target test uses unrounded exact net and fee',()=>{expect(run({...x,hypotheticalPrice:'24'})?.meetsTarget).toBe(false);expect(run({...x,hypotheticalPrice:'24.01'})?.meetsTarget).toBe(true);});
