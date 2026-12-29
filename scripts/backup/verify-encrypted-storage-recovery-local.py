"""Offline storage recovery. Compare authorized downloads with source ETag/size, encrypt and read back in a local ephemeral BLOB store. Never print file paths or contents; never write provider storage."""
import sys, json, hashlib, base64, io, zipfile, sqlite3, warnings
from pathlib import Path, PurePosixPath
warnings.filterwarnings('ignore')
from pgpy import PGPKey, PGPMessage
from pgpy.constants import SymmetricKeyAlgorithm, CompressionAlgorithm
root=Path(sys.argv[1]); downloads=Path(sys.argv[2]); archive=Path(sys.argv[3]); key_path=Path(sys.argv[4]); expected_manifest_hash=sys.argv[5]
key,_=PGPKey.from_file(str(key_path)); pub=key.pubkey
m=key.decrypt(PGPMessage.from_blob(base64.b64decode((root/'storage-object-manifest.gpg.b64').read_text(),validate=True))).message
raw=m.encode('utf8') if isinstance(m,str) else bytes(m)
if hashlib.sha256(raw).hexdigest()!=expected_manifest_hash and isinstance(m,str):raw=m.encode('latin1')
assert hashlib.sha256(raw).hexdigest()==expected_manifest_hash
rows=json.loads(raw);source={x['name']:x for x in rows};assert len(source)==len(rows)
found={};unexpected=bad=duplicate=0
for f in downloads.iterdir():
 if not f.is_file() or not zipfile.is_zipfile(f):continue
 with zipfile.ZipFile(f) as z:
  for info in z.infolist():
   if info.is_dir(): continue
   name=info.filename
   if name not in source:
    unexpected+=1;continue
   # Do not extract to disk; use explicit exact source path and byte size.
   parts=PurePosixPath(name).parts
   assert not PurePosixPath(name).is_absolute() and '..' not in parts
   e=source[name];data=z.read(info)
   if len(data)!=int(e['size']) or hashlib.md5(data).hexdigest()!=e['etag'].strip('"').lower():bad+=1;continue
   if name in found:
    if found[name]!=data:bad+=1
    else:duplicate+=1
   else:found[name]=data
missing=len(source)-len(found)
if bad or missing or unexpected:
 print(json.dumps({'status':'held','sourceObjects':len(source),'matchedObjects':len(found),'missing':missing,'bad':bad,'unexpected':unexpected,'duplicateExactDownloads':duplicate}));sys.exit(1)
manifest={'sourceManifestSha256':expected_manifest_hash,'objects':[{'name':name,'bucket_id':e['bucket_id'],'size':int(e['size']),'etag':e['etag'],'sha256':hashlib.sha256(found[name]).hexdigest(),'metadata':e} for name,e in sorted(source.items())]}
zipbuf=io.BytesIO()
with zipfile.ZipFile(zipbuf,'w',compression=zipfile.ZIP_DEFLATED,compresslevel=6) as z:
 z.writestr('__recovery__/object-manifest.json',json.dumps(manifest,separators=(',',':'),ensure_ascii=False))
 for name,data in sorted(found.items()):z.writestr(name,data)
plain=zipbuf.getvalue(); archive_sha=hashlib.sha256(plain).hexdigest()
message=PGPMessage.new(plain,compression=CompressionAlgorithm.Uncompressed);encrypted=pub.encrypt(message,cipher=SymmetricKeyAlgorithm.AES256)
archive.write_bytes(bytes(encrypted));archive.chmod(0o600)
# Real local restore of every original byte into a transactional BLOB mirror.
decrypted=key.decrypt(PGPMessage.from_blob(archive.read_bytes())).message
payload=bytes(decrypted) if not isinstance(decrypted,str) else decrypted.encode('latin1')
assert hashlib.sha256(payload).hexdigest()==archive_sha
conn=sqlite3.connect(':memory:');conn.execute('create table storage_objects(bucket_id text not null,name text not null,data blob not null,sha256 text not null,primary key(bucket_id,name))')
with zipfile.ZipFile(io.BytesIO(payload)) as restored, conn:
 check=json.loads(restored.read('__recovery__/object-manifest.json'));assert check==manifest
 for item in check['objects']:
  data=restored.read(item['name']);assert len(data)==item['size'];assert hashlib.sha256(data).hexdigest()==item['sha256'];assert hashlib.md5(data).hexdigest()==item['etag'].strip('"').lower()
  conn.execute('insert into storage_objects values(?,?,?,?)',(item['bucket_id'],item['name'],data,item['sha256']))
 restored_count=0;restored_bytes=0
 for item in check['objects']:
  row=conn.execute('select data,sha256 from storage_objects where bucket_id=? and name=?',(item['bucket_id'],item['name'])).fetchone();assert row and len(row[0])==item['size'] and hashlib.sha256(row[0]).hexdigest()==row[1]==item['sha256'];restored_count+=1;restored_bytes+=len(row[0])
 assert restored_count==len(rows) and restored_bytes==sum(int(x['size']) for x in rows)
conn.close()
proof={'status':'verified_actual_encrypted_storage_byte_recovery_local','sourceObjects':len(source),'matchedObjects':len(found),'restoredObjects':restored_count,'restoredBytes':restored_bytes,'sourceETagMatches':len(found),'duplicateExactDownloads':duplicate,'sourceManifestSha256':expected_manifest_hash,'restoredArchiveSha256':archive_sha,'encryptedArchiveSha256':hashlib.sha256(archive.read_bytes()).hexdigest(),'providerStorageRestore':False,'liveWrites':0,'privateKeyIncluded':False}
(root/'storage-byte-recovery-proof.json').write_text(json.dumps(proof,indent=2)+'\n');print(json.dumps(proof))
