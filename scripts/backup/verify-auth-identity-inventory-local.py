"""Verify encrypted non-credential provider identity inventory against restored public references. Does not create real Auth users/sessions or handle password hashes, tokens, or factors' secrets."""
import sys, json, base64, hashlib, sqlite3, warnings
from pathlib import Path
warnings.filterwarnings('ignore')
from pgpy import PGPKey, PGPMessage
root=Path(sys.argv[1]); key,_=PGPKey.from_file(sys.argv[2]);expected=sys.argv[3];meta=Path(sys.argv[4]);
def decrypt(path,sha):
 m=key.decrypt(PGPMessage.from_blob(base64.b64decode(path.read_text(),validate=True))).message
 raw=m.encode('utf8') if isinstance(m,str) else bytes(m)
 if hashlib.sha256(raw).hexdigest()!=sha and isinstance(m,str):raw=m.encode('latin1')
 assert hashlib.sha256(raw).hexdigest()==sha
 return json.loads(raw)
auth=decrypt(root/'auth-identity-inventory.gpg.b64',expected)
source_manifest=json.loads((root/'source-manifest.json').read_text());table_hash={x['table_name']:x['sha256'] for x in source_manifest['expected']};fks=json.loads((meta/'finova-baseline-fk-edges.json').read_text());
assert all(x['ref_table']=='users' and x['ref_columns']=='{id}' for x in fks if x['ref_schema']=='auth')
refs=set(); bytable={}
for f in fks:
 if f['ref_schema']=='auth':bytable.setdefault(f['table_name'],[]).append(f['columns'].strip('{}'))
public_users=set();
for table, columns in bytable.items():
 for row in decrypt(root/(table+'.gpg.b64'),table_hash[table]):
  for c in columns:
   if row.get(c) is not None:refs.add(row[c])
for u in decrypt(root/'users.gpg.b64',table_hash['users']):public_users.add(u['id'])
ids={x['id'] for x in auth['users']};assert len(ids)==len(auth['users']);assert refs<=ids and public_users<=ids
# Isolated metadata recovery, not a provider authentication or session clone.
conn=sqlite3.connect(':memory:');conn.execute('pragma foreign_keys=on');conn.executescript('create table au(id text primary key,payload text not null);create table identity(id text primary key,user_id text not null references au(id),payload text not null);create table factor(id text primary key,user_id text not null references au(id),payload text not null);create table app_profile(id text primary key references au(id));')
with conn:
 for row in auth['users']:conn.execute('insert into au values(?,?)',(row['id'],json.dumps(row,sort_keys=True)))
 for row in auth['identities']:conn.execute('insert into identity values(?,?,?)',(row['id'],row['user_id'],json.dumps(row,sort_keys=True)))
 for row in auth['mfa_factor_inventory']:conn.execute('insert into factor values(?,?,?)',(row['id'],row['user_id'],json.dumps(row,sort_keys=True)))
 for uid in public_users:conn.execute('insert into app_profile values(?)',(uid,))
 for table,rows in [('au',auth['users']),('identity',auth['identities']),('factor',auth['mfa_factor_inventory'])]:
  actual=[json.loads(r[0]) for r in conn.execute('select payload from '+table)]
  assert sorted(actual,key=lambda x:x['id'])==sorted(rows,key=lambda x:x['id'])
 assert conn.execute('pragma foreign_key_check').fetchall()==[]
conn.close()
proof={'status':'verified_noncredential_identity_inventory_local','providerUsers':len(ids),'providerIdentities':len(auth['identities']),'mfaFactorInventory':len(auth['mfa_factor_inventory']),'publicProfileIds':len(public_users),'authForeignKeyReferences':len(refs),'allPublicIdsMatched':True,'providerIdentitiesWithoutPublicProfiles':len(ids-public_users),'providerAuthLoginRestored':False,'passwordHashesOrTokensExported':False,'mfaSecretsExported':False,'liveWrites':0,'sourceManifestSha256':expected}
(root/'auth-identity-inventory-proof.json').write_text(json.dumps(proof,indent=2)+'\n');print(json.dumps(proof))
