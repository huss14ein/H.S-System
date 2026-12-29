// TEST ONLY: authenticated encryption and local staged owner recovery.
// Provide a 32-byte random key from an independently managed key vault. Never persist
// the key beside the archive, log it, embed it in the frontend, or export real data.
import {createCipheriv,createDecipheriv,createHash,randomBytes} from 'node:crypto';
import {validateArchive,restoreOwnerArchiveToEmptyOfflineTarget} from './owner-recovery.mjs';
const digest=bytes=>createHash('sha256').update(bytes).digest('hex');
const demand=(ok,msg)=>{if(!ok)throw Error(msg);};
const hex=/^[0-9a-f]{64}$/;
const keyCheck=k=>demand(Buffer.isBuffer(k)&&k.length===32,'Independent 256-bit recovery key required');
const strictBase64=s=>{demand(typeof s==='string'&&s.length<=256*1024*1024&&s.length%4===0&&/^[A-Za-z0-9+/]*={0,2}$/.test(s),'Invalid or oversized archive field');const b=Buffer.from(s,'base64');demand(b.toString('base64')===s,'Noncanonical archive encoding');return b;};
const header=(keyId,nonce)=>({version:1,algorithm:'AES-256-GCM',key_id:keyId,nonce:nonce.toString('base64')});
const serial=x=>Buffer.from(JSON.stringify(x),'utf8');
export function sealOwnerArchive(a,{key,keyId,trustedSha}){
 keyCheck(key);demand(typeof keyId==='string'&&/^[A-Za-z0-9_-]{1,80}$/.test(keyId),'Explicit key custody identifier required');
 validateArchive(a,trustedSha);
 const nonce=randomBytes(12),h=header(keyId,nonce),cipher=createCipheriv('aes-256-gcm',key,nonce,{authTagLength:16});cipher.setAAD(serial(h));const plaintext=serial(a);
 try{const ciphertext=Buffer.concat([cipher.update(plaintext),cipher.final()]);const envelope={...h,ciphertext:ciphertext.toString('base64'),auth_tag:cipher.getAuthTag().toString('base64')};return {envelope,receipt:{version:1,key_id:keyId,archive_sha256:trustedSha,ciphertext_sha256:digest(serial(envelope))}};}finally{plaintext.fill(0);}
}
export function openOwnerArchive(envelope,{key,receipt,expectedKeyId,expectedOwner}){
 keyCheck(key);demand(receipt?.version===1&&hex.test(receipt.archive_sha256)&&hex.test(receipt.ciphertext_sha256)&&receipt.key_id===expectedKeyId,'Independent trusted recovery receipt required');
 demand(envelope?.version===1&&envelope.algorithm==='AES-256-GCM'&&envelope.key_id===expectedKeyId,'Archive format or key custody mismatch');
 const nonce=strictBase64(envelope.nonce),tag=strictBase64(envelope.auth_tag),body=strictBase64(envelope.ciphertext);demand(nonce.length===12&&tag.length===16,'Invalid archive authentication metadata');
 // The independent receipt binds the exact ciphertext; the AEAD binds the header.
 demand(digest(serial(envelope))===receipt.ciphertext_sha256,'Encrypted archive changed');
 const decipher=createDecipheriv('aes-256-gcm',key,nonce,{authTagLength:16});decipher.setAAD(serial(header(expectedKeyId,nonce)));decipher.setAuthTag(tag);
 let buffer;try{buffer=Buffer.concat([decipher.update(body),decipher.final()]);}catch{throw Error('Archive authentication failed');}
 try{const a=JSON.parse(buffer.toString('utf8'));validateArchive(a,receipt.archive_sha256);demand(a.owner===expectedOwner,'Archive belongs to a different owner');return a;}finally{buffer.fill(0);}
}
export async function recoverSealedOwnerArchiveToOfflineTarget(db,envelope,opts){
 demand(opts.explicitConfirm===true,'Explicit isolated-target recovery confirmation required');
 const a=openOwnerArchive(envelope,opts);
 return restoreOwnerArchiveToEmptyOfflineTarget(db,a,{trustedSha:opts.receipt.archive_sha256,owner:opts.expectedOwner,explicitConfirm:true,stagePrivateObjects:true});
}
