#!/usr/bin/env python3
"""RecipeBook tools: keep every recipe in the standard format and the index in step.

  python3 tools/recipe.py fix FILE...     normalize text to plain ASCII and rewrite the file neatly
  python3 tools/recipe.py check [FILE...] validate recipes (all of them when no file is named)
  python3 tools/recipe.py index           rebuild index.json from recipes/
  python3 tools/recipe.py slug "Title"    print the id a title gets
  python3 tools/recipe.py all             fix + check every recipe, then rebuild the index

A recipe lives at recipes/<category>/<id>.json; see README.md for the format. Text is kept to
plain ASCII (1/2 not the fraction sign, 350 F not the degree sign) because the X4 Pro's fonts
draw only basic characters. Standard library only.
"""
import datetime, glob, hashlib, json, os, re, sys, unicodedata

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCHEMA = 1
ID_RE = re.compile(r'^[a-z0-9]+(?:-[a-z0-9]+)*$')
DATE_RE = re.compile(r'^\d{4}-\d{2}-\d{2}$')

REPLACE = [
    ('½', '1/2'), ('⅓', '1/3'), ('⅔', '2/3'), ('¼', '1/4'), ('¾', '3/4'),
    ('⅕', '1/5'), ('⅖', '2/5'), ('⅗', '3/5'), ('⅘', '4/5'), ('⅙', '1/6'),
    ('⅚', '5/6'), ('⅛', '1/8'), ('⅜', '3/8'), ('⅝', '5/8'), ('⅞', '7/8'),
    ('⁄', '/'), ('°', ' deg '), ('‘', "'"), ('’', "'"), ('‚', "'"),
    ('“', '"'), ('”', '"'), ('„', '"'), ('′', "'"), ('″', '"'),
    ('–', '-'), ('—', ' - '), ('―', ' - '), ('−', '-'), ('…', '...'),
    ('×', 'x'), (' ', ' '), (' ', ' '), (' ', ' '), ('•', '-'),
    ('·', '-'), ('®', ''), ('™', ''), ('©', ''), ('¿', ''), ('¡', ''),
]


def ascii_text(s):
    """Plain ASCII: fractions spelled out, smart quotes straightened, accents dropped."""
    s = str(s)
    s = re.sub(r'(\d)([\u00bc-\u00be\u2150-\u215e])', r'\1 \2', s)   # 1 and a half sign -> "1 1/2"
    for a, b in REPLACE:
        s = s.replace(a, b)
    s = unicodedata.normalize('NFKD', s)
    s = ''.join(ch for ch in s if not unicodedata.combining(ch))
    s = s.encode('ascii', 'ignore').decode('ascii')
    s = re.sub(r'(\d) deg ([FC])\b', r'\1 \2', s)          # 350 deg F -> 350 F
    s = re.sub(r'\s+', ' ', s).strip()
    return s


def slug(title):
    s = ascii_text(title).lower()
    s = re.sub(r"['\"]", '', s)
    s = re.sub(r'[^a-z0-9]+', '-', s).strip('-')
    return s[:60].rstrip('-') or 'recipe'


def categories():
    with open(os.path.join(ROOT, 'categories.json'), encoding='utf-8') as f:
        return json.load(f)['categories']


def walk_text(v):
    if isinstance(v, str):
        return ascii_text(v)
    if isinstance(v, list):
        return [walk_text(x) for x in v]
    if isinstance(v, dict):
        return {k: walk_text(x) for k, x in v.items()}
    return v


def fix(path):
    with open(path, encoding='utf-8') as f:
        r = json.load(f)
    r = walk_text(r)
    # drop empty optional pieces so the files stay tidy
    for k in ('author', 'description', 'yield'):
        if k in r and not r[k]:
            del r[k]
    for k in ('tags', 'notes'):
        if k in r:
            r[k] = [x for x in r[k] if x]
            if not r[k]:
                del r[k]
    for k in ('ingredients', 'steps'):
        for g in r.get(k, []):
            g['items'] = [x for x in g.get('items', []) if x]
            g.setdefault('name', '')
        r[k] = [g for g in r.get(k, []) if g['items']]
    order = ['schema', 'id', 'title', 'category', 'source', 'author', 'description', 'yield', 'servings',
             'time', 'tags', 'ingredients', 'steps', 'notes', 'added']
    out = {k: r[k] for k in order if k in r}
    out.update({k: v for k, v in r.items() if k not in out})
    with open(path, 'w', encoding='ascii') as f:
        json.dump(out, f, indent=2, ensure_ascii=True)
        f.write('\n')


def problems(path):
    errs = []
    try:
        raw = open(path, 'rb').read()
        r = json.loads(raw.decode('utf-8'))
    except Exception as e:  # noqa: BLE001
        return [f'not readable JSON: {e}']
    if any(b > 127 for b in raw):
        errs.append('has characters beyond plain ASCII (run fix)')
    cats = {c['id'] for c in categories()}
    if r.get('schema') != SCHEMA:
        errs.append(f'schema must be {SCHEMA}')
    rid = r.get('id', '')
    if not isinstance(rid, str) or not ID_RE.match(rid):
        errs.append('id must be lower-case words joined by hyphens')
    if not isinstance(r.get('title'), str) or not r['title'].strip():
        errs.append('title is required')
    cat = r.get('category')
    if cat not in cats:
        errs.append(f'category {cat!r} is not in categories.json')
    rel = os.path.relpath(os.path.abspath(path), ROOT).replace(os.sep, '/')
    if rel != f'recipes/{cat}/{rid}.json':
        errs.append(f'file should be recipes/{cat}/{rid}.json, not {rel}')
    src = r.get('source')
    if not isinstance(src, dict) or not str(src.get('url', '')).startswith(('http://', 'https://')):
        errs.append('source.url (the page the recipe came from) is required')
    elif 'name' in src and not isinstance(src['name'], str):
        errs.append('source.name must be text')
    for k in ('author', 'description', 'yield'):
        if k in r and not isinstance(r[k], str):
            errs.append(f'{k} must be text')
    if 'servings' in r and not (isinstance(r['servings'], int) and r['servings'] > 0):
        errs.append('servings must be a whole number')
    if 'time' in r:
        t = r['time']
        if not isinstance(t, dict) or any(k not in ('prep', 'cook', 'total') or not isinstance(v, int) or v < 0 for k, v in t.items()):
            errs.append('time holds prep, cook and total in whole minutes')
    for k in ('tags', 'notes'):
        if k in r and not (isinstance(r[k], list) and all(isinstance(x, str) and x for x in r[k])):
            errs.append(f'{k} must be a list of text')
    for k in ('ingredients', 'steps'):
        gs = r.get(k)
        if not isinstance(gs, list) or not gs:
            errs.append(f'{k} must be a list of groups')
            continue
        for g in gs:
            if not isinstance(g, dict) or not isinstance(g.get('name', ''), str) or not isinstance(g.get('items'), list) or not g['items'] \
                    or not all(isinstance(x, str) and x.strip() for x in g['items']):
                errs.append(f'each {k} group is {{"name": text, "items": [text, ...]}} with at least one item')
                break
    if not DATE_RE.match(str(r.get('added', ''))):
        errs.append('added must be a date like 2026-12-02')
    return errs


def recipe_files():
    return sorted(glob.glob(os.path.join(ROOT, 'recipes', '*', '*.json')))


def check(paths):
    paths = paths or recipe_files()
    bad = 0
    ids = {}
    for p in recipe_files():
        try:
            rid = json.load(open(p, encoding='utf-8')).get('id')
        except Exception:  # noqa: BLE001
            continue
        ids.setdefault(rid, []).append(p)
    for p in paths:
        errs = problems(p)
        rid = None
        try:
            rid = json.load(open(p, encoding='utf-8')).get('id')
        except Exception:  # noqa: BLE001
            pass
        if rid and len(ids.get(rid, [])) > 1:
            errs.append('another recipe has the same id: ' + ', '.join(os.path.relpath(x, ROOT) for x in ids[rid] if x != p))
        for e in errs:
            print(f'{os.path.relpath(p, ROOT)}: {e}')
        bad += bool(errs)
    print(f'{len(paths) - bad} of {len(paths)} recipe(s) ok')
    return bad == 0


def build_index():
    cats = categories()
    by = {c['id']: [] for c in cats}
    total = 0
    for p in recipe_files():
        raw = open(p, 'rb').read()
        r = json.loads(raw.decode('utf-8'))
        if r.get('category') not in by:
            continue
        t = r.get('time') or {}
        mins = t.get('total') or ((t.get('prep') or 0) + (t.get('cook') or 0)) or None
        by[r['category']].append({
            'id': r['id'], 'title': r['title'],
            'path': os.path.relpath(p, ROOT).replace(os.sep, '/'),
            'minutes': mins, 'yield': r.get('yield') or (f"Serves {r['servings']}" if r.get('servings') else ''),
            'added': r.get('added', ''),
            'rev': hashlib.sha1(raw).hexdigest()[:8],
        })
        total += 1
    out = {'schema': SCHEMA, 'updated': datetime.date.today().isoformat(), 'count': total, 'categories': []}
    for c in cats:
        rs = sorted(by[c['id']], key=lambda x: x['title'].lower())
        entry = {'id': c['id'], 'name': c['name']}
        if c.get('short'):
            entry['short'] = c['short']
        entry['recipes'] = rs
        out['categories'].append(entry)
    with open(os.path.join(ROOT, 'index.json'), 'w', encoding='ascii') as f:
        json.dump(out, f, indent=1, ensure_ascii=True)
        f.write('\n')
    print(f'index.json: {total} recipe(s) in {sum(1 for c in out["categories"] if c["recipes"])} categories')


def main(argv):
    if not argv:
        print(__doc__); return 1
    cmd, rest = argv[0], argv[1:]
    if cmd == 'fix':
        for p in rest:
            fix(p)
        return 0
    if cmd == 'check':
        return 0 if check(rest) else 1
    if cmd == 'index':
        build_index(); return 0
    if cmd == 'slug':
        print(slug(' '.join(rest))); return 0
    if cmd == 'all':
        for p in recipe_files():
            fix(p)
        ok = check([])
        build_index()
        return 0 if ok else 1
    print(__doc__); return 1


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
