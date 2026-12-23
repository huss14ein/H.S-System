import {describe,it,expect,vi} from 'vitest';
import {persistHouseholdProfileSnapshot} from '../services/householdAutoSetup';
const snapshot={adults:3,kids:2,overrides:[],profile:'Moderate' as const,expectedMonthlySalary:null};
function dummy(result:any){
 const calls:any[]=[];const q:any={insert:(v:any)=>{calls.push(['insert',v]);return q},update:(v:any)=>{calls.push(['update',v]);return q},eq:(...v:any[])=>{calls.push(['eq',...v]);return q},select:(v:any)=>{calls.push(['select',v]);return q},maybeSingle:()=>Promise.resolve(result)};
 return {calls,supabase:{from:(t:string)=>{calls.push(['from',t]);return q}} as any};
}
describe('explicit household profile save',()=>{
 it('inserts only a confirmed missing row, scoped to its owner',async()=>{const d=dummy({data:{profile:snapshot},error:null});await persistHouseholdProfileSnapshot({snapshot,supabase:d.supabase,ownerId:'owner-a',baseline:{ownerId:'owner-a',profile:null}});expect(d.calls[1]).toEqual(['insert',{user_id:'owner-a',profile:snapshot}]);});
 it('preserves extension fields and compares original profile before update',async()=>{const original={adults:2,kids:1,extension:'keep'};const d=dummy({data:{profile:{...original,...snapshot}},error:null});await persistHouseholdProfileSnapshot({snapshot,supabase:d.supabase,ownerId:'a',baseline:{ownerId:'a',profile:original}});expect(d.calls).toContainEqual(['update',{profile:{...original,...snapshot}}]);expect(d.calls).toContainEqual(['eq','user_id','a']);expect(d.calls).toContainEqual(['eq','profile',JSON.stringify(original)]);});
 it('rejects mismatched owner before any DB call',async()=>{const d=dummy({});await expect(persistHouseholdProfileSnapshot({snapshot,supabase:d.supabase,ownerId:'b',baseline:{ownerId:'a',profile:null}})).rejects.toThrow(/owner changed/);expect(d.calls).toEqual([]);});
 it.each([{data:null,error:null},{data:null,error:{message:'conflict'}}])('does not claim a conflicting/missing return saved',async(result)=>{const d=dummy(result);await expect(persistHouseholdProfileSnapshot({snapshot,supabase:d.supabase,ownerId:'a',baseline:{ownerId:'a',profile:{adults:1}}})).rejects.toThrow(/not saved/);});
 it('rejects invalid draft before DB call',async()=>{const d=dummy({});await expect(persistHouseholdProfileSnapshot({snapshot:{...snapshot,adults:1.5},supabase:d.supabase,ownerId:'a',baseline:{ownerId:'a',profile:null}})).rejects.toThrow(/Invalid/);expect(d.calls).toEqual([]);});
});
