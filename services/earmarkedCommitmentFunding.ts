/** Segregated commitment funding is a designation of existing assets, never a new asset/expense.
 * All values are exact SAR halala observed at a common date. Unknown liquidity or value is held. */
export type EarmarkedAssetView={assetId:string;basis:'cash'|'investment';observedMinor:number|null;spendableMinor:number|null;observedOn:string;liquidBy?:string|null};
export type EarmarkedAllocation={id:string;commitmentId:string;assetId:string;principalMinor:number;currentMinor:number|null;cashAvailableMinor:number|null;asOf:string;sourceId:string};
export type CommitmentNeed={id:string;requiredMinor:number;readyBy:string;flexibilityNote?:string};
const validMinor=(n:unknown):n is number=>typeof n==='number'&&Number.isSafeInteger(n)&&n>=0;
export function reviewEarmarkedCommitments(needs:CommitmentNeed[],assets:EarmarkedAssetView[],allocations:EarmarkedAllocation[],asOf:string){
 const unique=<T>(v:T[],key:(a:T)=>string)=>new Map(v.map(a=>[key(a),a]));
 const needMap=unique(needs,n=>n.id),assetMap=unique(assets,a=>a.assetId);
 if(needMap.size!==needs.length||assetMap.size!==assets.length||unique(allocations,a=>a.id).size!==allocations.length||unique(allocations,a=>a.sourceId).size!==allocations.length)throw Error('Duplicate commitment, allocation, or source identity');
 if(needs.some(n=>!validMinor(n.requiredMinor)||!/^\d{4}-\d\d-\d\d$/.test(n.readyBy)))throw Error('Invalid commitment');
 for(const asset of assets){
  if((asset.observedMinor!==null&&!validMinor(asset.observedMinor))||(asset.spendableMinor!==null&&!validMinor(asset.spendableMinor))||(asset.observedMinor!==null&&asset.spendableMinor!==null&&asset.spendableMinor>asset.observedMinor))throw Error('Invalid asset evidence');
 }
 for(const a of allocations){
  const asset=assetMap.get(a.assetId);
  if(!asset||!needMap.has(a.commitmentId)||!validMinor(a.principalMinor)||(a.currentMinor!==null&&!validMinor(a.currentMinor))||(a.cashAvailableMinor!==null&&!validMinor(a.cashAvailableMinor))||(a.currentMinor!==null&&a.cashAvailableMinor!==null&&a.cashAvailableMinor>a.currentMinor))throw Error('Invalid allocation evidence');
 }
 // A verified asset may be divided, but total attributed current value / available liquidity must not exceed source.
 for(const asset of assets){
  const linked=allocations.filter(a=>a.assetId===asset.assetId);
  const value=linked.reduce((s,a)=>s+(a.currentMinor??0),0),cash=linked.reduce((s,a)=>s+(a.cashAvailableMinor??0),0);
  if(!Number.isSafeInteger(value)||!Number.isSafeInteger(cash))throw Error('Allocation precision overflow');
  const common=asset.observedOn===asOf&&linked.every(a=>a.asOf===asOf);
  if(common&&((asset.observedMinor!==null&&value>asset.observedMinor)||(asset.spendableMinor!==null&&cash>asset.spendableMinor)))throw Error('Asset assigned more than once beyond evidence');
 }
 return needs.map(n=>{
  const linked=allocations.filter(a=>a.commitmentId===n.id);
  const valid=linked.length>0&&linked.every(a=>{const source=assetMap.get(a.assetId)!;return a.asOf===asOf&&source.observedOn===asOf&&source.observedMinor!==null&&a.currentMinor!==null;});
  const liquidityValid=valid&&linked.every(a=>{const source=assetMap.get(a.assetId)!;return source.spendableMinor!==null&&a.cashAvailableMinor!==null;});
  const sum=(f:(a:EarmarkedAllocation)=>number)=>{const s=linked.reduce((v,a)=>v+f(a),0);if(!Number.isSafeInteger(s))throw Error('Allocation precision overflow');return s};
  const principal=sum(a=>a.principalMinor);
  const value=valid?sum(a=>a.currentMinor!):null;
  // Market investments don't become cash by reaching a target date. Real available cash must be evidenced.
  const cash=liquidityValid?sum(a=>assetMap.get(a.assetId)!.basis==='cash'?a.cashAvailableMinor!:0):null;
  return {id:n.id,asOf,requiredMinor:n.requiredMinor,principalMinor:linked.length?principal:null,
   currentDesignatedValueMinor:value,gainOrLossMinor:value===null?null:value-principal,
   confirmedCashMinor:cash,cashFundingGapMinor:cash===null?null:Math.max(0,n.requiredMinor-cash),
   readyBy:n.readyBy,flexibilityNote:n.flexibilityNote??null,needsLiquidityReview:cash===null||cash<n.requiredMinor,
   newAssetMinor:0,newExpenseMinor:0};
 });
}
