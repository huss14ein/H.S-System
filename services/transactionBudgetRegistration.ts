/** Register the actual purpose without fabricating a current envelope. The owner
 * can explicitly select a category previously registered in their own budget
 * history; members and active fiscal policies retain their narrower server scope. */
export function missingEnvelopeRegistrations(
  ownBudgetHistory: ReadonlyArray<{category:string}>, currentCategories:readonly string[],
  owner:boolean, activePolicy:boolean, held:boolean,
):string[]{
  if(!owner||activePolicy||held)return [];
  const current=new Set(currentCategories.map(c=>c.trim().toLowerCase()));
  const missing=new Map<string,string>();
  for(const b of ownBudgetHistory){
    const cat=b.category?.trim(),key=cat?.toLowerCase();
    if(cat&&key&&!current.has(key)&&!missing.has(key))missing.set(key,cat);
  }
  return [...missing.values()].sort((a,b)=>a.localeCompare(b));
}
