#!/usr/bin/env python3
"""Conservative SQL dependency inventory. NEVER an executable migration plan."""
import collections, hashlib, json, pathlib, re, sys, subprocess
root=pathlib.Path(sys.argv[1]).resolve()
metadata=pathlib.Path(sys.argv[2]).resolve()
out=pathlib.Path(sys.argv[3]).resolve()
manifest=json.loads((root/'docs/finova-release-sql-inventory.json').read_text())
catalog=json.loads((metadata/'finova-release-observed-catalog.json').read_text())
fk=json.loads((metadata/'finova-baseline-fk-edges.json').read_text())
items={x['path']:x for x in manifest['candidates']}
assert len(items)==manifest['changed_test_only_sql']
for path in manifest['versioned_migrations']:
    sql=(root/path).read_bytes()
    s=sql.decode()
    items[path]={'path':path,'sha256':hashlib.sha256(sql).hexdigest(),'created_table_names':re.findall(r'\bcreate\s+table\s+(?:if\s+not\s+exists\s+)?(?:[a-z_][a-z0-9_]*\.)?"?([a-z_][a-z0-9_]*)',s,re.I),'defined_functions':re.findall(r'\bcreate\s+(?:or\s+replace\s+)?function\s+(?:[a-z_][a-z0-9_]*\.)?"?([a-z_][a-z0-9_]*)',s,re.I)}
assert len(items)==manifest['changed_test_only_sql']+manifest['changed_versioned_migrations']
tables=collections.defaultdict(set); functions=collections.defaultdict(set)
actual_tables={(x['schema_name'],x['table_name']) for x in catalog['tables']}
actual_functions={(x['schema_name'],x['function_name']) for x in catalog['functions']}
for path,entry in items.items():
    sql=(root/path).read_bytes()
    assert hashlib.sha256(sql).hexdigest()==entry['sha256'],path
    for name in entry['created_table_names']:tables[name.lower()].add(path)
    for name in entry['defined_functions']:functions[name.lower()].add(path)
files={}
# Retain function body text (dependencies can appear inside). Remove comments,
# not quoted strings; these are intentionally hints and can include false matches.
for path in items:
    s=(root/path).read_text()
    s=re.sub(r'/\*.*?\*/',' ',s,flags=re.S)
    s=re.sub(r'--[^\n]*',' ',s)
    files[path]=s
edges=collections.defaultdict(set); reasons=collections.defaultdict(set); collisions=[]
unresolved=collections.defaultdict(set); external=collections.defaultdict(set)
qualified=re.compile(r'\b(public|finova_security|auth|storage)\s*\.\s*"?([a-z_][a-z0-9_]*)"?\s*(\()?',re.I)
# DDL relation references, including unqualified FROM/JOIN/UPDATE/INSERT/REFERENCES.
relation=re.compile(r'\b(?:references|join|from|insert\s+into|update|alter\s+table|delete\s+from|on\s+table)\s+(?:only\s+)?(?:(public|finova_security|auth|storage)\.)?"?([a-z_][a-z0-9_]*)"?',re.I)
for path,s in files.items():
    def add(name,providers,kind):
        providers=sorted(set(providers)-{path})
        if len(providers)==1:
            dest=providers[0]
            edges[path].add(dest);reasons[(path,dest)].add(kind+':'+name)
        elif providers:
            collisions.append({'consumer':path,'name':name,'kind':kind,'possible_providers':providers})
    for m in qualified.finditer(s):
        schema,name,paren=m.group(1).lower(),m.group(2).lower(),m.group(3)
        if schema in ('auth','storage'):external[path].add(schema+'.'+name);continue
        if paren and name in functions and (schema,name) not in actual_functions:
            add(name,functions[name],'qualified_function')
        elif name in tables and (schema,name) not in actual_tables:
            add(name,tables[name],'qualified_relation')
        elif (schema,name) not in actual_tables and (schema,name) not in actual_functions and name not in functions and name not in tables:
            # Could be composite type, function, relation, or false hint.
            unresolved[path].add(schema+'.'+name)
    for m in relation.finditer(s):
        schema,name=m.group(1),m.group(2).lower()
        if schema in ('auth','storage'):external[path].add(schema+'.'+name)
        elif name in tables and (schema or 'public',name) not in actual_tables:
            add(name,tables[name],'relation_token')
# Source-tested pairing evidence: detect scripts with explicit paths;
# report as co-tested only (not guaranteed execution order).
evidence=collections.defaultdict(list)
for p in [*root.glob('*.mjs'),*root.glob('scripts/**/*.mjs'),*root.glob('tests/**/*.ts')]:
    s=p.read_text(errors='replace')
    referenced=[f for f in items if f in s or pathlib.Path(f).name in s]
    if len(referenced)>1:
        evidence[str(p.relative_to(root))]=sorted(referenced)
# Tarjan SCC, cycles require manual semantic split/review.
index=0; stack=[]; onstack=set(); idx={}; low={}; components=[]
def visit(x):
    global index
    idx[x]=low[x]=index;index+=1;stack.append(x);onstack.add(x)
    for y in sorted(edges[x]):
        if y not in idx:visit(y);low[x]=min(low[x],low[y])
        elif y in onstack:low[x]=min(low[x],idx[y])
    if low[x]==idx[x]:
        comp=[]
        while True:
            y=stack.pop();onstack.remove(y);comp.append(y)
            if y==x:break
        components.append(sorted(comp))
for x in sorted(items):
    if x not in idx:visit(x)
assert sum(map(len,components))==len(items)
result={'status':'REVIEW ONLY — conservative text hints, not semantic or deployable order',
 'candidate_count':len(items),'catalog_table_count':len(actual_tables),'observed_fk_count':len(fk),
 'candidate_table_names':len(tables),'candidate_function_names':len(functions),
 'duplicate_candidate_table_declarations':{k:sorted(v) for k,v in tables.items() if len(v)>1},
 'duplicate_candidate_function_declarations':{k:sorted(v) for k,v in functions.items() if len(v)>1},
 'name_matches_live_table':sorted(k for k in tables if ('public',k) in actual_tables),
 'name_matches_live_function':sorted(k for k in functions if ('public',k) in actual_functions or ('finova_security',k) in actual_functions),
 'candidate_dependency_hints':[{'consumer':a,'possible_provider':b,'evidence':sorted(reasons[(a,b)])} for a,b in sorted(reasons)],
 'ambiguous_provider_hints':sorted({json.dumps(c,sort_keys=True) for c in collisions}),
 'cycles':[x for x in components if len(x)>1],
 'qualified_unresolved_hints':{k:sorted(v) for k,v in sorted(unresolved.items())},
 'provider_schema_refs':{k:sorted(v) for k,v in sorted(external.items())},
 'co_referenced_test_scripts':dict(sorted(evidence.items())),
 'limitations':['Function overload/signature/return-type and replacement semantics not inferred. Dynamic SQL, quoted names and implicit dependencies require review. Name-level references can be false positives. Existing functions may have incompatible signatures; tests co-reference files without proving full release order. No promotion, no source row access or changes.']}
# Parse JSON strings into objects, avoid duplicated collision records.
result['ambiguous_provider_hints']=[json.loads(x) for x in result['ambiguous_provider_hints']]
out.write_text(json.dumps(result,indent=2)+'\n')
print(json.dumps({k:(len(v) if isinstance(v,(list,dict)) else v) for k,v in result.items()},indent=2))
