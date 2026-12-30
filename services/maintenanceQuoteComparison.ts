export type QuoteItem={name:string;a:string;b:string};
export type QuoteSide={labour:string;fees:string;warranty:string};
const minor=(s:string):bigint|null=>{
 const value=s.trim();
 if(!/^\d{1,10}(?:\.\d{1,2})?$/.test(value))return null;
 const [whole,fraction='']=value.split('.');
 return BigInt(whole)*100n+BigInt(fraction.padEnd(2,'0'));
};
export const quoteMoney=(n:bigint)=>`${n<0n?'-':''}${(n<0n?-n:n)/100n}.${((n<0n?-n:n)%100n).toString().padStart(2,'0')} SAR`;
export function compareMaintenanceQuotes(rows:QuoteItem[],a:QuoteSide,b:QuoteSide){
 if(!rows.length||rows.some(r=>!r.name.trim())||new Set(rows.map(r=>r.name.trim().toLowerCase())).size!==rows.length)return null;
 const items=rows.map(r=>({name:r.name.trim(),a:minor(r.a),b:minor(r.b)}));
 const labourA=minor(a.labour),labourB=minor(b.labour),feesA=minor(a.fees),feesB=minor(b.fees);
 if(items.some(r=>r.a===null||r.b===null)||labourA===null||labourB===null||feesA===null||feesB===null)return null;
 const detail=[...items.map(r=>({name:r.name,a:r.a!,b:r.b!,difference:r.b!-r.a!})),{name:'Labour',a:labourA,b:labourB,difference:labourB-labourA},{name:'Other fees & tax',a:feesA,b:feesB,difference:feesB-feesA}];
 const totalA=detail.reduce((n,r)=>n+r.a,0n),totalB=detail.reduce((n,r)=>n+r.b,0n);
 return {detail,totalA,totalB,difference:totalB-totalA,cheaper:totalA===totalB?'equal':totalA<totalB?'A':'B',warrantyA:a.warranty.trim()||null,warrantyB:b.warranty.trim()||null};
}
