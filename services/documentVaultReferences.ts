import type {VaultDocument} from '../types';
type Db={from:(table:string)=>any};
function verify(result:{data?:unknown;error?:{message?:string}|null},id:string,uid:string){
 if(result.error)throw Error(result.error.message||'Vault reference write failed.');
 const r=result.data as {id?:string;user_id?:string}|null;
 if(r?.id!==id||r.user_id!==uid)throw Error('Vault reference acknowledgement unavailable; refresh before retrying.');
}
function ready(db:Db|null|undefined,uid:string|undefined):[Db,string]{if(!db||!uid)throw Error('Approved owner connection required.');return [db,uid];}
export async function saveVaultReference(db:Db|null|undefined,uid:string|undefined,doc:VaultDocument){
 const [client,user]=ready(db,uid);if(!doc.title.trim())throw Error('Title required.');
 const result=await client.from('vault_documents').insert({id:doc.id,user_id:user,title:doc.title.trim(),kind:doc.kind,notes:doc.notes??null}).select('id,user_id').single();
 verify(result,doc.id,user);
}
export async function removeVaultReference(db:Db|null|undefined,uid:string|undefined,id:string){
 const [client,user]=ready(db,uid);const result=await client.from('vault_documents').delete().match({id,user_id:user}).select('id,user_id').single();verify(result,id,user);
}
export function filterVaultReferences(rows:VaultDocument[],query:string,kind:VaultDocument['kind']|'all'){
 const q=query.trim().toLocaleLowerCase();
 return rows.filter(r=>(kind==='all'||r.kind===kind)&&(!q||[r.title,r.notes??'',r.kind].some(x=>x.toLocaleLowerCase().includes(q)))).sort((a,b)=>(b.createdAt??'').localeCompare(a.createdAt??'')||a.title.localeCompare(b.title));
}
