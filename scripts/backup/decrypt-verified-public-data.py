"""Local pipeline only. Decrypt table ciphertext in memory, validate source hash, and pipe exact text bytes to an isolated restore process. Never log records or private keys."""
import sys, json, base64, hashlib, warnings
from pathlib import Path
warnings.filterwarnings('ignore')
from pgpy import PGPKey, PGPMessage
root=Path(sys.argv[1]); key_file=Path(sys.argv[2]); manifest=json.loads((root/'source-manifest.json').read_text())
key,_=PGPKey.from_file(str(key_file))
for row in manifest['expected']:
    name=row['table_name']
    if not name.replace('_','').isalnum(): raise RuntimeError('Invalid table identifier')
    encrypted=base64.b64decode((root/(name+'.gpg.b64')).read_text(),validate=True)
    decrypted=key.decrypt(PGPMessage.from_blob(encrypted)).message
    raw=decrypted.encode('utf-8') if isinstance(decrypted,str) else bytes(decrypted)
    def matches(value):return hashlib.sha256(value).hexdigest()==row['sha256'] and len(value)==int(row['bytes'])
    # pgcrypto literal format 't' can be exposed as Latin-1 by PGPy;
    # accept an encoding only when exact source SHA-256 and byte count match.
    if not matches(raw) and isinstance(decrypted,str):
        try: candidate=decrypted.encode('latin-1')
        except UnicodeEncodeError: candidate=b''
        if matches(candidate):raw=candidate
    if not matches(raw): raise RuntimeError('Source fingerprint mismatch')
    print(json.dumps({'table_name':name,'payload':base64.b64encode(raw).decode('ascii')},separators=(',',':')),flush=True)
