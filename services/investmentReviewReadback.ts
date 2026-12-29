type R=Record<string,unknown>;
export type InvestmentReviewIntent={id:string;digest:string;reverse:boolean;reason:string};
export function exactInvestmentReviewReadback(rows:R[],intent:InvestmentReviewIntent):boolean{
 const found=rows.filter(r=>r.id===intent.id);
 if(found.length!==1)return false;
 const r=found[0];
 if(r.financial_posting===true)return false;
 return intent.reverse?r.review_status==='voided'&&typeof r.void_reason==='string'&&r.void_reason.trim()===intent.reason.trim():r.review_status==='committed'&&r.digest===intent.digest&&r.financial_posting===false;
}
