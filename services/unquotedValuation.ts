import type {AssetType} from '../types';
import {decimalRational,mulR,exactFraction,type ExactFraction} from './exactVerifiedRealizedProjection';
export const isUnquotedAssetType=(t:AssetType|string)=>['Property','Land','Vehicle','Jewelry','Artworks and collectibles','Islamic finance instruments','Household Goods','Electronics','Other'].includes(t);
export const exactNativeDecimal=(s:string)=>/^\d{1,20}(\.\d{1,18})?$/.test(s);
export function exactUnitMark(units:string,nav:string):ExactFraction|null{if(!exactNativeDecimal(units)||!exactNativeDecimal(nav))return null;const q=decimalRational(units);if(q.n<=0n)return null;return exactFraction(mulR(q,decimalRational(nav)));}
export function exactRetirementMinorValue(s:string):string|null{if(!/^\d{1,15}(\.\d{1,2})?$/.test(s))return null;const [w,f='']=s.split('.');return w+'.'+f.padEnd(2,'0');}
export function exactPercentLabel(r:ExactFraction|null|undefined):string{if(!r||! /^-?\d+$/.test(r.numerator)||!/^\d+$/.test(r.denominator)||BigInt(r.denominator)<=0n)return 'Unavailable';return r.denominator==='1'?r.numerator+'%':r.numerator+' / '+r.denominator+'% (exact)';}
