import {it,expect} from 'vitest';
import {targetAverageScenario as calculate} from '../services/targetAverageScenario';
it('uses whole-share ceiling and order fee without rounding the decision',()=>{
 const r=calculate('10','20','10','15','0.01')!;
 expect(r.minimum).toBe('11');expect(r.targetScenario?.meetsTarget).toBe(true);expect(r.one.meetsTarget).toBe(false);
 expect(r.targetScenario?.cost).toBe('110.01000000');
});
it('exact boundary, already met and unreachable',()=>{
 expect(calculate('10','20','10','15','0')?.minimum).toBe('10');
 expect(calculate('10','20','10','20','50')?.minimum).toBe('0');
 expect(calculate('10','20','15','15','0')?.minimum).toBeNull();
});
it('supports fractional existing quantity but only whole new shares',()=>{
 expect(calculate('2.5','20','10','15','0')?.minimum).toBe('3');
 expect(calculate('2.5','20','10','15','0')?.two.meetsTarget).toBe(false);
 expect(calculate('2.5','20','10','15','0')?.targetScenario?.meetsTarget).toBe(true);
});
it('rejects missing or unsupported inputs',()=>{
 expect(calculate('0','20','10','15','0')).toBeNull();expect(calculate('2','20','1e-2','15','0')).toBeNull();
 expect(calculate('2','20','10','15','1.000000001')).toBeNull();
});
