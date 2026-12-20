#!/usr/bin/env python3
"""Stage narrowly scoped changes to the existing Docker Compose auth settings."""
import re
import sys
from pathlib import Path

base, override, target=map(Path,sys.argv[1:])
def auth_block(text):
    lines=text.splitlines(keepends=True)
    found=[i for i,line in enumerate(lines) if re.fullmatch(r'  auth:\s*(?:#.*)?\n?',line)]
    if not found: return lines,None,None
    if len(found)!=1: raise SystemExit('Ambiguous auth service; no changes made.')
    start=found[0]
    end=next((i for i in range(start+1,len(lines)) if re.match(r'^ {0,2}[^ \t#\r\n]',lines[i])),len(lines))
    return lines,start,end

def change(text, add):
    lines,start,end=auth_block(text)
    if start is None:
        if add: raise SystemExit('Auth service not found in base Compose file.')
        return text,False
    hits=[]
    for i in range(start+1,end):
        if re.match(r'^\s*(?:-\s+)?GOTRUE_PASSWORD_MIN_LENGTH\s*[:=]',lines[i]):
            hits.append(i)
    for i in hits:
        m=re.match(r'^(\s*(?:-\s+)?GOTRUE_PASSWORD_MIN_LENGTH\s*[:=]).*$',lines[i].rstrip('\r\n'))
        if not m: raise SystemExit('Unexpected password setting.')
        sep=m.group(1)
        lines[i]=sep+(' 8' if sep.endswith(':') else '8')+'\n'
    if hits or not add: return ''.join(lines),bool(hits)
    envs=[i for i in range(start+1,end) if re.fullmatch(r'    environment:\s*(?:#.*)?\n?',lines[i])]
    if len(envs)!=1:raise SystemExit('Unexpected Auth environment layout.')
    i=envs[0]
    sample=next((l for l in lines[i+1:end] if l.strip() and not l.lstrip().startswith('#')),'')
    if re.match(r'^      -\s+',sample): entry='      - GOTRUE_PASSWORD_MIN_LENGTH=8\n'
    elif re.match(r'^      [A-Za-z_][A-Za-z0-9_]*:',sample): entry='      GOTRUE_PASSWORD_MIN_LENGTH: "8"\n'
    else: raise SystemExit('Unexpected Auth environment format.')
    lines.insert(i+1,entry)
    return ''.join(lines),True

a=base.read_text(); b=override.read_text()
a,has_a=change(a,False); b,has_b=change(b,False)
if not (has_a or has_b): a,_=change(a,True)
(target/'docker-compose.yml').write_text(a)
(target/'docker-compose.override.yml').write_text(b)
