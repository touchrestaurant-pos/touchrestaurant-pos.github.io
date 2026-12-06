"""Adds (or replaces) a migration as a numbered step in lib/data/local_schema.dart.

Usage: python3 tools/add_local_step.py supabase/migrations/045_sell_ready.sql
Statements are split on top-level ';' (outside $$ bodies and quotes) and joined with ';;'.
"""
import os, re, sys

def split_sql(sql):
    out, cur, i, n = [], [], 0, len(sql)
    in_dollar = None; in_q = False
    while i < n:
        c = sql[i]
        if in_dollar:
            if sql.startswith(in_dollar, i):
                cur.append(in_dollar); i += len(in_dollar); in_dollar = None; continue
            cur.append(c); i += 1; continue
        if in_q:
            cur.append(c); i += 1
            if c == "'": in_q = False
            continue
        if c == '-' and sql.startswith('--', i):
            j = sql.find('\n', i); j = n if j < 0 else j
            i = j; continue
        if c == "'":
            in_q = True; cur.append(c); i += 1; continue
        if c == '$':
            m = re.match(r'\$[A-Za-z_]*\$', sql[i:])
            if m:
                in_dollar = m.group(0); cur.append(in_dollar); i += len(in_dollar); continue
        if c == ';':
            s = ''.join(cur).strip()
            if s: out.append(s)
            cur = []; i += 1; continue
        cur.append(c); i += 1
    s = ''.join(cur).strip()
    if s: out.append(s)
    return out

def main():
    path = sys.argv[1]
    name = os.path.splitext(os.path.basename(path))[0]
    stmts = split_sql(open(path).read())
    body = ';;\n'.join(stmts) + ';;'
    q = "'''"
    if q in body:
        q = '"""'
        if q in body: raise SystemExit('SQL contains both kinds of triple quotes - cannot embed')
    block = "    '%s': r%s\n%s\n    %s,\n" % (name, q, '\n'.join('      ' + l if l.strip() else '' for l in body.split('\n')), q)
    dart = 'lib/data/local_schema.dart'
    src = open(dart).read()
    pat = re.compile(r"    '%s': r?(?:'''|\"\"\").*?\n    (?:'''|\"\"\"),\n" % re.escape(name), re.S)
    if pat.search(src):
        src = pat.sub(lambda m: block, src)
    else:
        marker = '  };\n\n  /// Runs any steps this database has not had yet.'
        if marker not in src: raise SystemExit('marker not found')
        src = src.replace(marker, block + marker, 1)
    open(dart, 'w').write(src)
    print('step', name, len(stmts), 'statements')

main()
