/** Shared exact SAR evidence arithmetic; never converts booked cents via JS Number. */
export const validDate=(x:unknown):x is string=>typeof x==='string'&&/^\d{4}-\d{2}-\d{2}$/.test(x)&&Number.isFinite(Date.parse(x+'T00:00:00Z'))&&new Date(x+'T00:00:00Z').toISOString().slice(0,10)===x;
export function sarCents(x:unknown):bigint {
 if(typeof x!=='string'||! /^-?(?:0|[1-9]\d{0,20})(?:\.\d{1,20})?$/.test(x))throw Error('Exact SAR decimal strings required.');
 const neg=x.startsWith('-'),[whole,frac='']=(neg?x.slice(1):x).split('.');
 if(/[^0]/.test(frac.slice(2)))throw Error('Sub-halalas are not supported.');
 return (BigInt(whole)*100n+BigInt((frac+'00').slice(0,2)))*(neg?-1n:1n);
}
export function sarString(c:bigint):string {const x=c<0n?-c:c;return (c<0n?'-':'')+String(x/100n)+'.'+String(x%100n).padStart(2,'0');}
