#!/usr/bin/env python3
"""scripts/design.py — the design handoff behind scripts/design.sh (WORKFLOW.md → Design handoff).

A feature whose look was approved on a Claude Design canvas carries that canvas in the hub:
Features/design/{feature}/ holds the canvas's own files (canvas.json and one .dc.html per board,
plain HTML with inline styles) plus design.json, the manifest written here. The feature file maps
every board to a view and its component files ("## Design Map"); the dispatcher copies the folder
into each worktree as untracked .design/, so the implementing session reads the look from its
source instead of from a paraphrase.

The download itself needs a session's artifact tool (the canvas is private to its owner); every
step after it is mechanical and lives here:

  import <feature> <dir> --url <u> --version <v> [--updated <iso>]
                                                   copy a downloaded canvas (a folder holding canvas.json,
                                                   or holding project/canvas.json) into Features/design/<feature>/,
                                                   write design.json, print the board table. Exit 3 when the
                                                   board SET changed since the previous import.
                                                   Records a design_import event in the metrics ledger
                                                   (--updated: the canvas's last-edit time, UTC ISO).
  status <feature>                                 the pin (url, version, date) and the board table
  check <feature>                                  folder intact, feature file pinned to it, every board mapped
                                                   or declared not built, every mapped board in a prompt
  stage <feature> <dir>                            copy the folder to <dir>/.design (the dispatcher calls this)
  archive <feature> <folder>                       move the folder to <folder>/design (close-out)
  list                                             every imported design

Exit 0 ok, 1 a check failed or the input is wrong, 3 (import only) the board set changed.
"""
import argparse
import datetime
import glob
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys

HUB = os.environ.get('HUB_DIR') or os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DESIGNS = os.path.join(HUB, 'Features', 'design')
MANIFEST = 'design.json'
MAX_FILE = 2 * 1024 * 1024          # a canvas file larger than this is skipped (and named)
BOARD_RE = re.compile(r'[\w./-]+\.dc\.html')
IMPORT_RE = re.compile(r'<dc-import\b([^>]*)>', re.I)
ATTR_RE = re.compile(r'([\w:-]+)\s*=\s*"([^"]*)"')


def die(msg, code=1):
    sys.stderr.write('[design] ERROR: %s\n' % msg)
    sys.exit(code)


def kebab(name):
    if not re.match(r'^[a-z0-9][a-z0-9-]*$', name or ''):
        die("feature '%s' is not a kebab name (the {name} of Features/FEATURE-{name}.md)" % name)
    return name


def sha256(path):
    h = hashlib.sha256()
    with open(path, 'rb') as fh:
        for chunk in iter(lambda: fh.read(65536), b''):
            h.update(chunk)
    return h.hexdigest()


def folder(feature):
    return os.path.join(DESIGNS, feature)


def load_manifest(feature):
    p = os.path.join(folder(feature), MANIFEST)
    if not os.path.isfile(p):
        return None
    with open(p, encoding='utf-8') as fh:
        return json.load(fh)


def canvas_boards(canvas):
    """[(file, title, w, h)] in the canvas's reading order. A canvas with pages keeps its boards in
    the same top-level map; `order` lists them, and anything it leaves out follows by position."""
    boards = canvas.get('boards') or {}
    order = [f for f in (canvas.get('order') or []) if f in boards]
    rest = sorted((f for f in boards if f not in order),
                  key=lambda f: ((boards[f] or {}).get('y', 0), (boards[f] or {}).get('x', 0), f))
    out = []
    for f in order + rest:
        b = boards[f] or {}
        out.append((f, (b.get('title') or '').strip() or f, b.get('w'), b.get('h')))
    return out


def renders(path):
    """The sibling boards a board mounts with <dc-import>, with the props that select their state.
    A board that is only a wrapper shows nothing of its own: the look is in the imported file."""
    try:
        with open(path, encoding='utf-8', errors='replace') as fh:
            text = fh.read()
    except OSError:
        return []
    out = []
    for m in IMPORT_RE.finditer(text):
        attrs = dict(ATTR_RE.findall(m.group(1)))
        name = attrs.pop('name', None)
        if not name:
            continue
        props = {k: v for k, v in attrs.items() if not k.startswith('hint-')}
        out.append({'file': name + '.dc.html', 'props': props})
    return out


def renders_cell(rs):
    if not rs:
        return '—'
    cells = []
    for r in rs:
        props = ', '.join('%s=%s' % (k, v) for k, v in sorted(r['props'].items()))
        cells.append('`%s`%s' % (r['file'], ' (%s)' % props if props else ''))
    return '; '.join(cells).replace('|', '\\|')


def board_table(man):
    lines = ['| Board | File | Size | Renders |', '|---|---|---|---|']
    for b in man['boards']:
        size = '%s×%s' % (b.get('w'), b.get('h')) if b.get('w') and b.get('h') else '—'
        lines.append('| %s | `%s` | %s | %s |' % (b['title'].replace('|', '\\|'), b['file'], size,
                                                  renders_cell(b.get('renders'))))
    extra = [f['path'] for f in man.get('files', [])
             if f['path'].endswith('.dc.html') and f['path'] not in {b['file'] for b in man['boards']}]
    for p in extra:
        lines.append('| (component, not a board) | `%s` | — | — |' % p)
    return '\n'.join(lines)


def summary(man):
    total = sum(f['bytes'] for f in man.get('files', []))
    return ('design: %s — "%s", %d board(s), %d file(s), %d KB, version %s, imported %s'
            % (man['feature'], man.get('title') or '?', len(man['boards']), len(man.get('files', [])),
               round(total / 1024), man.get('version') or '?', man.get('imported') or '?'))


# ---------------------------------------------------------------- import

def find_project(src):
    for cand in (src, os.path.join(src, 'project')):
        if os.path.isfile(os.path.join(cand, 'canvas.json')):
            return cand
    die('no canvas.json in %s (or in its project/ folder) — pass the folder the canvas files were saved to' % src)


def cmd_import(a):
    feature = kebab(a.feature)
    src = find_project(os.path.abspath(a.dir))
    try:
        with open(os.path.join(src, 'canvas.json'), encoding='utf-8') as fh:
            canvas = json.load(fh)
    except (OSError, ValueError) as e:
        die('cannot read canvas.json: %s' % e)
    boards = canvas_boards(canvas)
    if not boards:
        die('canvas.json lists no board — is this a Claude Design canvas?')
    missing = [f for f, _, _, _ in boards if not os.path.isfile(os.path.join(src, f))]
    if missing:
        die('board file(s) named by canvas.json were not downloaded: %s — read every project/ path of the artifact'
            % ', '.join(missing))

    old = load_manifest(feature)
    dest = folder(feature)
    tmp = dest + '.importing'
    shutil.rmtree(tmp, ignore_errors=True)
    os.makedirs(tmp)
    files, skipped = [], []
    for root, _, names in os.walk(src):
        for n in sorted(names):
            p = os.path.join(root, n)
            rel = os.path.relpath(p, src).replace(os.sep, '/')
            if rel == MANIFEST or n == '.DS_Store':
                continue
            if os.path.getsize(p) > MAX_FILE:
                skipped.append(rel)
                continue
            os.makedirs(os.path.dirname(os.path.join(tmp, rel)), exist_ok=True)
            shutil.copyfile(p, os.path.join(tmp, rel))
            files.append({'path': rel, 'bytes': os.path.getsize(p), 'sha256': sha256(p)})
    files.sort(key=lambda f: f['path'])
    by_path = {f['path']: f for f in files}
    man = {
        'feature': feature,
        'title': ((canvas.get('title') or '').strip() or None),
        'url': a.url or (old or {}).get('url'),
        'version': a.version or None,
        'imported': datetime.date.today().isoformat(),
        'boards': [{'file': f, 'title': t, 'w': w, 'h': h, 'sha256': by_path[f]['sha256'],
                    'renders': renders(os.path.join(tmp, f))} for f, t, w, h in boards],
        'files': files,
    }
    with open(os.path.join(tmp, MANIFEST), 'w', encoding='utf-8') as fh:
        json.dump(man, fh, indent=2, ensure_ascii=False)
        fh.write('\n')
    shutil.rmtree(dest, ignore_errors=True)
    os.makedirs(DESIGNS, exist_ok=True)
    os.rename(tmp, dest)

    print(summary(man))
    code = 0
    added = removed = changed = []
    if old is None:
        print('change: first import')
    else:
        was = {b['file']: b.get('sha256') for b in old.get('boards', [])}
        now = {b['file']: b['sha256'] for b in man['boards']}
        added = [f for f in now if f not in was]
        removed = [f for f in was if f not in now]
        changed = [f for f in now if f in was and was[f] != now[f]]
        if added or removed:
            print('change: BOARD SET CHANGED — added: %s; removed: %s%s'
                  % (', '.join(added) or 'none', ', '.join(removed) or 'none',
                     ('; content changed: ' + ', '.join(changed)) if changed else ''))
            print('        the feature file\'s Design Map must be updated (a design decision) before this goes further')
            code = 3
        elif changed:
            print('change: %d board(s) changed since the previous import (version %s): %s'
                  % (len(changed), old.get('version') or '?', ', '.join(changed)))
        else:
            print('change: unchanged since the previous import')
    if skipped:
        print('skipped (over %d KB): %s' % (MAX_FILE // 1024, ', '.join(skipped)))
    if not man['url']:
        print('warning: no --url given — the pin has no canvas link')
    if not man['version']:
        print('warning: no --version given — a later change to the canvas cannot be detected')
    record_import(man, a.updated, old is None, len(changed), bool(added or removed))
    print()
    print(board_table(man))
    return code


def record_import(man, updated, first, changed, set_changed):
    """Canvas activity for the metrics ledger. The canvas is edited on claude.ai, whose token usage
    no tool can read, so each import records what is observable instead: which canvas, which
    version, when it was last edited, how many boards. Never fails the import."""
    if updated and not re.match(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$', updated):
        print('warning: --updated %r is not UTC ISO (YYYY-MM-DDTHH:MM:SSZ) — not recorded' % updated)
        updated = ''
    cmd = [os.path.join(HUB, 'scripts', 'metrics.sh'), 'emit', 'design_import',
           '--feature', man['feature'], '--boards', str(len(man['boards'])),
           '--changed', str(changed), '--first', '1' if first else '0',
           '--board-set-changed', '1' if set_changed else '0']
    for flag, val in (('--url', man.get('url')), ('--version', man.get('version')),
                      ('--title', man.get('title')), ('--canvas-updated', updated)):
        if val:
            cmd += [flag, val]
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=60)
        if r.returncode != 0:
            print('warning: canvas activity not recorded in the metrics ledger: %s'
                  % (r.stderr.strip().splitlines() or ['?'])[-1])
    except (OSError, subprocess.SubprocessError) as e:
        print('warning: canvas activity not recorded in the metrics ledger: %s' % e)


# ---------------------------------------------------------------- status / list

def feature_file(feature):
    for pat in ('FEATURE-%s.md', 'BUG-%s.md'):
        p = os.path.join(HUB, 'Features', pat % feature)
        if os.path.isfile(p):
            return p
    return None


def cmd_status(a):
    man = load_manifest(kebab(a.feature))
    if man is None:
        die('no design imported for %s (Features/design/%s/%s is missing)' % (a.feature, a.feature, MANIFEST))
    print(summary(man))
    print('url: %s' % (man.get('url') or '(none)'))
    print()
    print(board_table(man))
    return 0


def cmd_list(_a):
    found = sorted(glob.glob(os.path.join(DESIGNS, '*', MANIFEST)))
    if not found:
        print('(no design imported — Features/design/ is empty)')
        return 0
    for p in found:
        with open(p, encoding='utf-8') as fh:
            print(summary(json.load(fh)))
    return 0


# ---------------------------------------------------------------- check

def section(text, heading):
    """Lines of the '## <heading>' section (up to the next '## '), or None when it is absent."""
    out, inside = [], False
    for line in text.splitlines():
        if re.match(r'^##\s', line):
            if inside:
                break
            inside = heading.lower() in re.sub(r'^##\s*', '', line).lower()
            continue
        if inside:
            out.append(line)
    return out if inside or out else None


def prompt_header(text, label):
    m = re.search(r'^> \*\*%s:\*\*[ \t]*(.*)$' % re.escape(label), text, re.M)
    return re.sub(r'<!--.*?-->', '', m.group(1)).replace('`', '').strip() if m else None


def cmd_check(a):
    feature = kebab(a.feature)
    fails, warns, oks = [], [], []
    man = load_manifest(feature)
    if man is None:
        print('CHECK design %s — FAILED' % feature)
        print('  ✖ Features/design/%s/%s is missing — import the canvas first (import-design skill)' % (feature, MANIFEST))
        return 1

    # -- the folder is what was imported
    bad = []
    for f in man.get('files', []):
        p = os.path.join(folder(feature), f['path'])
        if not os.path.isfile(p):
            bad.append(f['path'] + ' (missing)')
        elif sha256(p) != f['sha256']:
            bad.append(f['path'] + ' (edited)')
    if bad:
        fails.append('design files differ from the import — never edit them, re-import: %s' % ', '.join(bad[:8]))
    else:
        oks.append('%d file(s) intact, version %s' % (len(man.get('files', [])), man.get('version') or '?'))

    boards = [b['file'] for b in man['boards']]
    known = {f['path'] for f in man.get('files', [])}

    # -- the feature file is pinned to it and accounts for every board
    ff = feature_file(feature)
    mapped = []
    if ff is None:
        fails.append('no Features/FEATURE-%s.md (or BUG-%s.md) — write the feature file, with its Design line and Design Map'
                     % (feature, feature))
    else:
        with open(ff, encoding='utf-8') as fh:
            ftext = fh.read()
        m = re.search(r'^(?:>\s*)?\*\*Design:\*\*(.*)$', ftext, re.M)
        if not m:
            fails.append('%s has no `**Design:**` line (canvas link, version, folder)' % os.path.basename(ff))
        else:
            line = m.group(1)
            if man.get('version') and man['version'] not in line:
                fails.append('the `**Design:**` line does not name the imported version %s — update the line'
                             % man['version'])
            elif man.get('url') and man['url'].rstrip('/').rsplit('/', 1)[-1] not in line:
                fails.append('the `**Design:**` line does not link the imported canvas (%s)' % man['url'])
            else:
                oks.append('feature file pinned to the imported canvas')
        sec = section(ftext, 'Design Map')
        if sec is None:
            fails.append('%s has no `## Design Map` section' % os.path.basename(ff))
        else:
            rows = [l for l in sec if l.lstrip().startswith('|')]
            named_rows = set(BOARD_RE.findall('\n'.join(rows)))
            named_all = set(BOARD_RE.findall('\n'.join(sec)))
            mapped = [b for b in boards if b in named_rows]
            unaccounted = [b for b in boards if b not in named_all]
            unknown = sorted(n for n in named_all if n not in known)
            if unaccounted:
                fails.append('board(s) neither mapped nor declared not built in the Design Map: %s'
                             % ', '.join(unaccounted))
            if unknown:
                fails.append('the Design Map names file(s) the canvas does not have: %s' % ', '.join(unknown))
            if not unaccounted and not unknown:
                oks.append('Design Map: %d board(s) mapped, %d declared not built'
                           % (len(mapped), len(boards) - len(mapped)))

    # -- every mapped board reaches an implementing session
    prompts = []
    for p in sorted(glob.glob(os.path.join(a.prompts or os.path.join(HUB, 'Prompts'), 'PROMPT-*.md'))):
        with open(p, encoding='utf-8') as fh:
            ptext = fh.read()
        d = (prompt_header(ptext, 'Design') or '').split()[:1]
        if d and d[0] == feature:
            prompts.append((os.path.basename(p), ptext))
    if not prompts:
        oks.append('no prompt references this design yet')
    elif mapped:
        covered = set()
        for name, ptext in prompts:
            ref = section(ptext, 'Design Reference') or []
            covered |= set(BOARD_RE.findall('\n'.join(ref)))
        lost = [b for b in mapped if b not in covered]
        if lost:
            fails.append('mapped board(s) in no prompt\'s Design Reference (%s): %s'
                         % (', '.join(n for n, _ in prompts), ', '.join(lost)))
        else:
            oks.append('every mapped board is in a prompt\'s Design Reference (%d prompt(s))' % len(prompts))

    print('CHECK design %s — %s' % (feature, 'FAILED' if fails else ('ok (with warnings)' if warns else 'ok')))
    for m in fails: print('  ✖ ' + m)
    for m in warns: print('  ⚠ ' + m)
    for m in oks: print('  ✔ ' + m)
    return 1 if fails else 0


# ---------------------------------------------------------------- stage / archive

def cmd_stage(a):
    feature = kebab(a.feature)
    src = folder(feature)
    if not os.path.isfile(os.path.join(src, MANIFEST)):
        die('no design imported for %s (Features/design/%s/)' % (feature, feature))
    if not os.path.isdir(a.dir):
        die('not a directory: %s' % a.dir)
    dest = os.path.join(a.dir, '.design')
    shutil.rmtree(dest, ignore_errors=True)
    shutil.copytree(src, dest)
    n = len(load_manifest(feature)['boards'])
    print('%d board(s) staged in %s' % (n, dest))
    return 0


def tracked(path):
    r = subprocess.run(['git', '-C', HUB, 'ls-files', '--error-unmatch', os.path.relpath(path, HUB)],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return r.returncode == 0


def cmd_archive(a):
    feature = kebab(a.feature)
    src = folder(feature)
    if not os.path.isdir(src):
        print('no design folder for %s — nothing to archive' % feature)
        return 0
    dest_dir = os.path.abspath(a.folder if os.path.isabs(a.folder) else os.path.join(HUB, a.folder))
    if not os.path.isdir(dest_dir):
        die('archive folder does not exist: %s' % a.folder)
    dest = os.path.join(dest_dir, 'design')
    if os.path.exists(dest):
        die('%s already exists' % os.path.relpath(dest, HUB))
    if tracked(os.path.join(src, MANIFEST)):
        r = subprocess.run(['git', '-C', HUB, 'mv', os.path.relpath(src, HUB), os.path.relpath(dest, HUB)])
        if r.returncode != 0:
            die('git mv failed')
    else:
        shutil.move(src, dest)
    print('design archived: %s' % os.path.relpath(dest, HUB))
    return 0


def main(argv):
    ap = argparse.ArgumentParser(prog='design.sh', add_help=False)
    sub = ap.add_subparsers(dest='cmd')
    p = sub.add_parser('import'); p.add_argument('feature'); p.add_argument('dir')
    p.add_argument('--url', default=''); p.add_argument('--version', default='')
    p.add_argument('--updated', default='')
    p = sub.add_parser('status'); p.add_argument('feature')
    p = sub.add_parser('check'); p.add_argument('feature'); p.add_argument('--prompts', default='')
    p = sub.add_parser('stage'); p.add_argument('feature'); p.add_argument('dir')
    p = sub.add_parser('archive'); p.add_argument('feature'); p.add_argument('folder')
    sub.add_parser('list')
    a = ap.parse_args(argv)
    cmds = {'import': cmd_import, 'status': cmd_status, 'check': cmd_check, 'stage': cmd_stage,
            'archive': cmd_archive, 'list': cmd_list}
    if a.cmd not in cmds:
        die('usage: design.sh import|status|check|stage|archive|list …')
    return cmds[a.cmd](a)


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
