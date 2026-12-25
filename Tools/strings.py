#!/usr/bin/env python3
"""Turns strings.tsv into the four .lproj tables and checks that every key the app asks for exists in all of them."""
import re,sys,pathlib
root=pathlib.Path(__file__).resolve().parent.parent; out=root/'Overtone'/'Resources'
rows=[l.split('\t') for l in (root/'Tools/strings.tsv').read_text('utf-8').splitlines() if l.strip()]
bad=[r for r in rows if len(r)!=5 or not all(r)]; assert not bad, bad
keys={r[0] for r in rows}; assert len(keys)==len(rows), 'duplicate keys'
spec=lambda s: re.findall(r'%(?:\.\d+)?(?:ld|f|@)',s)
for r in rows:
    if r[0]=='line_format_text': continue
    assert all(spec(x)==spec(r[1]) for x in r[2:]), r
esc=lambda s:s.replace('\\','\\\\').replace('"','\\"')
for i,lang in enumerate(['en','zh-Hans','zh-HK','zh-Hant'],1):
    d=out/f'{lang}.lproj'; d.mkdir(parents=True,exist_ok=True)
    (d/'Localizable.strings').write_text(''.join(f'"{r[0]}" = "{esc(r[i])}";\n' for r in rows),'utf-8')
src=''.join(p.read_text('utf-8') for p in (root/'Overtone').rglob('*.swift'))
used=set(re.findall(r'\bL\("([a-z0-9_]+)"\s*[,)]',src))|{x for m in re.findall(r'\bL\(([^()"]*\? "[^()]*")\)',src) for x in re.findall(r'"([a-z0-9_]+)"',m)}|set(re.findall(r'(?:field|number|info)\("([a-z_]+)"',src))|set(re.findall(r'row\("([a-z_]+)", "',src))|{'sort_'+x for x in ('title','artist','year','added')}|{f'filter_{i}' for i in range(6)}|{'loudness_'+x for x in ('off','track','album','auto')}|set(re.findall(r'p\("(preset_[a-z]+)"',src))|{'repeat_all','repeat_one','off'}
used.discard('_'); used|=set(re.findall(r'note: "(note_[a-z_]+)"',src))|{'note_'+x for x in ('gdrive','dropbox','onedrive','baidu')}|{'other_apps_1','other_apps_2','other_apps_3'}
missing=used-keys; assert not missing, f'missing: {sorted(missing)}'
print(len(rows),'strings; unused:',sorted(keys-used))
