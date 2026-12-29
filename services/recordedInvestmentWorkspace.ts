import type {Holding,InvestmentPortfolio,InvestmentTransaction,TradeCurrency} from '../types';
export type RecordedHolding={key:string;portfolioId:string;portfolioName:string;accountId:string;currency:TradeCurrency|null;holding:Holding};
export type RecordedPositionHistory={rows:InvestmentTransaction[];unlinkedCount:number;ambiguousCount:number};
const validId=(s:unknown):s is string=>typeof s==='string'&&s.trim().length>0;
const symbol=(s:unknown)=>typeof s==='string'?s.trim().toUpperCase():'';
const validDate=(s:unknown)=>typeof s==='string'&&/^\d{4}-\d{2}-\d{2}(?:T.*)?$/.test(s)&&!Number.isNaN(Date.parse(s));
export function recordedInvestmentWorkspace(portfolios:readonly InvestmentPortfolio[],ownerId:string){
 if(!validId(ownerId))return [];
 const duplicatePortfolios=new Set(portfolios.filter((p,i)=>portfolios.findIndex(x=>x.id===p.id)!==i).map(p=>p.id));
 const result:RecordedHolding[]=[];
 for(const p of portfolios){
  if(p.user_id!==ownerId||!validId(p.id)||duplicatePortfolios.has(p.id)||!validId(p.sourceRecordedAccountId)||String(p.owner??'').trim()||!Array.isArray(p.holdings))continue;
  const seen=new Set<string>();
  for(const h of p.holdings){
   if(!validId(h.id)||seen.has(h.id)||p.holdings.filter(x=>x.id===h.id).length!==1||h.user_id!==ownerId||h.portfolio_id!==p.id||!symbol(h.symbol)||!Number.isFinite(h.quantity)||h.quantity<0)continue;
   seen.add(h.id);result.push({key:p.id+':'+h.id,portfolioId:p.id,portfolioName:p.name,accountId:p.sourceRecordedAccountId!,currency:p.sourceRecordedCurrency==='SAR'||p.sourceRecordedCurrency==='USD'?p.sourceRecordedCurrency:null,holding:h});
  }
 }
 return result.sort((a,b)=>a.portfolioName.localeCompare(b.portfolioName)||a.holding.symbol.localeCompare(b.holding.symbol)||a.key.localeCompare(b.key));
}
export function recordedPositionHistory(position:RecordedHolding,ownerId:string,transactions:readonly InvestmentTransaction[],all:readonly RecordedHolding[]):RecordedPositionHistory{
 const normalized=symbol(position.holding.symbol),sameInstrument=all.filter(p=>p.portfolioId===position.portfolioId&&symbol(p.holding.symbol)===normalized);
 const scoped=transactions.filter(t=>t.user_id===ownerId&&symbol(t.symbol)===normalized&&validDate(t.date));
 const explicit=scoped.filter(t=>t.portfolioId===position.portfolioId&&t.sourceRecordedAccountId===position.accountId);
 const unlinkedCount=scoped.filter(t=>!t.portfolioId&&t.sourceRecordedAccountId===position.accountId).length;
 if(sameInstrument.length!==1)return {rows:[],unlinkedCount,ambiguousCount:explicit.length};
 const idCounts=new Map<string,number>();for(const t of explicit)idCounts.set(t.id,(idCounts.get(t.id)??0)+1);
 const rows=explicit.filter(t=>validId(t.id)&&idCounts.get(t.id)===1).sort((a,b)=>b.date.localeCompare(a.date)||a.id.localeCompare(b.id));
 return {rows,unlinkedCount,ambiguousCount:explicit.length-rows.length};
}
