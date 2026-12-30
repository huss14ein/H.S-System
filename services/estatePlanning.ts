import type {EstateBeneficiary,PensionAccount} from '../types';
type Db={from:(table:string)=>any};
const exact=(value:string,allowZero:boolean):number|null=>{
 const normalized=value.trim();
 if(!/^\d{1,10}(?:\.\d{1,2})?$/.test(normalized))return null;
 const n=Number(normalized);
 return Number.isFinite(n)&&(allowZero?n>=0:n>0)?n:null;
};
export const parseEstateShare=(value:string)=>{if(!value.trim())return undefined;const n=exact(value,true);if(n===null||n>100)throw Error('Share must be 0–100, with at most two decimals, or blank if unknown.');return n;};
export const parsePensionBalance=(value:string)=>{const n=exact(value,true);if(n===null)throw Error('Enter the recorded balance with at most two decimals (zero only if confirmed).');return n;};
export function recordedEstateAllocation(rows:EstateBeneficiary[]){
 let basisPoints=0,unknown=0;
 for(const r of rows){if(r.sharePercent==null||!Number.isFinite(Number(r.sharePercent))||Number(r.sharePercent)<0||Number(r.sharePercent)>100){unknown++;continue;}const value=exact(String(r.sharePercent),true);if(value===null){unknown++;continue;}basisPoints+=Math.round(value*100);}
 return {percent:basisPoints/100,unknown,remaining:basisPoints<=10000?(10000-basisPoints)/100:null};
}
const authenticated=(db:Db|null|undefined,uid:string|undefined):[Db,string]=>{if(!db||!uid)throw Error('Approved account connection required.');return [db,uid];};
const verify=(r:{data?:unknown,error?:{message?:string}|null},id:string,uid:string)=>{if(r.error)throw Error(r.error.message||'Could not save record.');const data=r.data as {id?:string,user_id?:string}|null;if(data?.id!==id||data.user_id!==uid)throw Error('Server acknowledgement unavailable; refresh before retrying.');};
export async function saveEstateBeneficiary(db:Db|null|undefined,uid:string|undefined,row:EstateBeneficiary){
 const [client,user]=authenticated(db,uid);if(!row.name.trim())throw Error('Name is required.');
 if(row.sharePercent!==undefined)parseEstateShare(String(row.sharePercent));
 const r=await client.from('estate_beneficiaries').insert({id:row.id,user_id:user,name:row.name.trim(),relationship:row.relationship??null,share_percent:row.sharePercent??null}).select('id,user_id').single();verify(r,row.id,user);
}
export async function savePensionReference(db:Db|null|undefined,uid:string|undefined,row:PensionAccount){
 const [client,user]=authenticated(db,uid);if(!row.name.trim())throw Error('Name is required.');parsePensionBalance(String(row.balance));
 const r=await client.from('pension_accounts').insert({id:row.id,user_id:user,name:row.name.trim(),kind:row.kind,balance:row.balance,currency:row.currency}).select('id,user_id').single();verify(r,row.id,user);
}
export async function deleteEstateReference(db:Db|null|undefined,uid:string|undefined,table:'estate_beneficiaries'|'pension_accounts',id:string){
 const [client,user]=authenticated(db,uid);const r=await client.from(table).delete().match({id,user_id:user}).select('id,user_id').single();verify(r,id,user);
}
