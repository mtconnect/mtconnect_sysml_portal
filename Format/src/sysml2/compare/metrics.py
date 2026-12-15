#!/usr/bin/env python3
"""Count SysML v2 constructs in one or more directories of .sysml files.

usage: metrics.py label=dir[,dir...] ...   prints a tab-separated table, one column per label
"""
import re, sys, pathlib

PATTERNS = {
    'files': None,
    'lines': None,
    'non-blank lines': None,
    'part def': r'\bpart def\b',
    'abstract part def': r'\babstract part def\b',
    'attribute def': r'\battribute def\b',
    'enum def': r'\benum def\b',
    'enum literals': r'^\s*enum (?!def\b)',
    'metadata def': r'\bmetadata def\b',
    'connection def': r'\bconnection def\b',
    'state / action / calc defs': r'\b(state|action|calc|constraint|occurrence|item|port|interface|use case|requirement) def\b',
    'attribute usages': r'^\s*(constant )?(derived )?attribute (?!def\b)',
    'part usages (incl. ref)': r'^\s*(ref )?part (?!def\b)',
    'ref usages (ref part / ref)': r'^\s*ref\b',
    'redefinitions :>>': r':>>',
    'default values': r'\bdefault\b',
    'bound values =': r'(?<![=!<>:])=(?![=>])',
    'doc comments': r'^\s*doc\b',
    'metadata usages @': r'^\s*@',
    'introduced versions': r'introduced\s*=',
    'deprecated versions': r'deprecated\s*=|@[\w:]*deprecated\b',
    '__unnamed names': r'__unnamed',
    '*Association renames': r'\w+Association\b',
    'private members': r'^\s*private\b',
    'v1 TODO comments': r'//\s*v1:',
    'quoted names': r"'[^'\n]+'",
}

def stats(dirs):
    files = [f for d in dirs for f in sorted(pathlib.Path(d).rglob('*.sysml'))]
    text = [f.read_text(encoding='utf-8') for f in files]
    out = {'files': len(files), 'lines': sum(t.count('\n') for t in text),
           'non-blank lines': sum(1 for t in text for l in t.splitlines() if l.strip())}
    for k, p in PATTERNS.items():
        if p:
            out[k] = sum(len(re.findall(p, t, re.M)) for t in text)
    return out

cols = [a.split('=', 1) for a in sys.argv[1:]]
res = [(label, stats(ds.split(','))) for label, ds in cols]
print('\t'.join(['metric'] + [l for l, _ in res]))
for k in PATTERNS:
    print('\t'.join([k] + [str(r[k]) for _, r in res]))
