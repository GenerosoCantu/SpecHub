#!/usr/bin/env python3
"""scripts/promptcheck.py — the pre-dispatch gate behind `scripts/dispatch.sh check` (WORKFLOW.md 2c).

Step 2 no longer stops for a human review between the generated prompts and their dispatch, so
this script checks mechanically what that review used to catch, and `dispatch.sh run` refuses to
start a session while any check fails:

  header     every dispatch-header line is present and well-formed (Target repo is a git root,
             Branch is feature/… or fix/…, Recommended model starts with a tier name, Status is Generated)
  size       ≤ 12 KB hard cap (new module); > 8 KB only warns (the enhancement cap — the script
             cannot tell an enhancement from a new module)
  hub paths  the body names no spec-hub file: the implementing session cannot see this workspace
  contracts  every data row of a table under a Schema / Endpoint / Naming / Contract heading appears,
             cell for cell, in the service's spec files (NN-{service}.md and NN-{service}/*.md) —
             the rows are copied mechanically from the cascaded spec, so a missing row means the
             prompt drifted from the spec, or the spec was never cascaded
  pending    the spec files carry at least one `<!-- PENDING: … -->` marker (feature/ branches only:
             a Class A bug prompt copies from a spec that is already right)
  design     a prompt whose `> **Design:**` header names a feature has that feature's canvas imported
             (Features/design/{feature}/design.json) and a `## Design Reference` section naming board
             files the canvas really has; a frontend prompt of a feature that has an imported design
             and no Design header fails — the look would be invented again (`> **Design:** none —
             {reason}` declares a prompt that builds no designed view). Whether every mapped board
             reaches a prompt is a feature-level question: `scripts/design.sh check`, which
             `dispatch.sh check` runs after this script

Usage: promptcheck.py --hub <hub-dir> [--service <id>] [--repo <path>] [--no-spec] <prompt-file>...
Exit 0 when every prompt passes (warnings allowed), 1 when any check fails. Called by dispatch.sh,
which resolves the service and the repo path from the header; run it by hand only for debugging.
"""
import argparse
import glob
import json
import os
import re
import sys

TIERS = ('light', 'standard', 'advanced')
# Generated → Applied → (Agent-verified, staged program runner only) → Verified
STATUSES = ('Generated', 'Applied', 'Agent-verified', 'Verified')
HARD_CAP = 12 * 1024
SOFT_CAP = 8 * 1024
HEADER_LABELS = ('Target repo', 'Branch', 'Prerequisites', 'Status', 'Recommended model')
CONTRACT_HEADING = re.compile(r'schema|endpoint|naming|contract', re.I)
SEPARATOR_ROW = re.compile(r'^\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)*\|?\s*$')
HUB_PATH = re.compile(
    r'(?<![\w./-])(Features/|Prompts/|repo-instructions/'
    r'|(CONVENTIONS|WORKFLOW|STATUS|AGENTS|00-architecture-overview)\.md'
    r'|\d\d-[a-z][a-z0-9-]*(\.md|/[\w.-]+))(?![\w-])')


class Report:
    def __init__(self, name):
        self.name = name
        self.fails = []
        self.warns = []
        self.oks = []

    def ok(self, m): self.oks.append(m)
    def warn(self, m): self.warns.append(m)
    def fail(self, m): self.fails.append(m)

    def emit(self):
        state = 'FAILED' if self.fails else ('ok (with warnings)' if self.warns else 'ok')
        print('CHECK %s — %s' % (self.name, state))
        for m in self.fails: print('  ✖ ' + m)
        for m in self.warns: print('  ⚠ ' + m)
        for m in self.oks: print('  ✔ ' + m)


def header_field(text, label):
    m = re.search(r'^> \*\*%s:\*\*[ \t]*(.*)$' % re.escape(label), text, re.M)
    if not m:
        return None
    v = re.sub(r'<!--.*?-->', '', m.group(1)).replace('`', '').strip()
    return v


def norm_row(line):
    cells = [re.sub(r'\s+', ' ', c).strip() for c in line.strip().strip('|').split('|')]
    return '|'.join(cells)


def spec_files(hub, service):
    out = sorted(glob.glob(os.path.join(hub, '[0-9][0-9]-%s.md' % service)))
    out += sorted(glob.glob(os.path.join(hub, '[0-9][0-9]-%s' % service, '*.md')))
    return out


def sections(text):
    """[(heading, body)] split on '## ' / '### ' headings; the preamble has heading ''."""
    out, head, buf = [], '', []
    for line in text.splitlines():
        if re.match(r'^#{2,3}\s', line):
            out.append((head, buf))
            head, buf = re.sub(r'^#+\s*', '', line).strip(), []
        else:
            buf.append(line)
    out.append((head, buf))
    return out


def service_group(hub, service):
    """The group column (static | backend | frontend) of the service's spechub.conf row, or ''."""
    if not service:
        return ''
    try:
        with open(os.path.join(hub, 'spechub.conf'), encoding='utf-8') as fh:
            conf = fh.read()
    except OSError:
        return ''
    m = re.search(r'^%s\|[^|\n]*\|[^|\n]*\|[^|\n]*\|[^|\n]*\|\s*([a-z]+)\s*\|' % re.escape(service), conf, re.M)
    return m.group(1) if m else ''


def design_of_prompt(path, hub, service):
    """The imported design this prompt's feature has, from the file name: PROMPT-{service}-{feature}.md,
    or PROMPT-{service}-{feature}-{part}.md when a feature has several prompts on one service."""
    name = re.sub(r'\.md$', '', os.path.basename(path))
    rest = name[len('PROMPT-%s-' % service):] if service and name.startswith('PROMPT-%s-' % service) else None
    best = ''
    for man in glob.glob(os.path.join(hub, 'Features', 'design', '*', 'design.json')):
        f = os.path.basename(os.path.dirname(man))
        hit = (rest == f or rest.startswith(f + '-')) if rest is not None else name.endswith('-' + f)
        if hit and len(f) > len(best):
            best = f
    return best


def check_design(rep, text, path, hub, service):
    raw = header_field(text, 'Design')
    name = (raw or '').split()[:1]
    name = name[0] if name else ''
    if not name:
        f = design_of_prompt(path, hub, service)
        if f and service_group(hub, service) == 'frontend':
            rep.fail('feature `%s` has an approved design (Features/design/%s/) but this frontend prompt has no '
                     '`> **Design:** %s` header line and no `## Design Reference` section — add both, or '
                     '`> **Design:** none — {reason}` when it builds no designed view' % (f, f, f))
        return
    if name.lower() == 'none':
        if len((raw or '').split()) < 2:
            rep.warn('`> **Design:** none` gives no reason')
        else:
            rep.ok('no design for this prompt (declared)')
        return
    man_path = os.path.join(hub, 'Features', 'design', name, 'design.json')
    if not os.path.isfile(man_path):
        rep.fail('Design `%s` is not imported (Features/design/%s/design.json is missing) — import the canvas first'
                 % (name, name))
        return
    with open(man_path, encoding='utf-8') as fh:
        man = json.load(fh)
    known = {f['path'] for f in man.get('files', [])}
    ref = None
    for head, lines in sections(text):
        if 'design reference' in head.lower():
            ref = '\n'.join(lines)
    if ref is None:
        rep.fail('Design `%s` is named in the header but the prompt has no `## Design Reference` section' % name)
        return
    named = sorted(set(re.findall(r'[\w./-]+\.dc\.html', ref)))
    named = [n[len('.design/'):] if n.startswith('.design/') else n for n in named]
    unknown = [n for n in named if n not in known]
    if not named:
        rep.fail('the Design Reference names no board file (`*.dc.html`) — copy the rows of the feature file\'s Design Map')
    elif unknown:
        rep.fail('the Design Reference names file(s) the imported canvas does not have: %s'
                 % ', '.join('`%s`' % u for u in unknown))
    else:
        rep.ok('design `%s`: %d board file(s) referenced, all imported (version %s)'
               % (name, len(named), man.get('version') or '?'))


def check_prompt(path, hub, service, repo, no_spec):
    rep = Report(os.path.basename(path))
    try:
        with open(path, encoding='utf-8') as fh:
            text = fh.read()
    except OSError as e:
        rep.fail('cannot read: %s' % e)
        return rep

    # -- header
    missing = [l for l in HEADER_LABELS if header_field(text, l) is None]
    if missing:
        rep.fail('dispatch header missing: %s' % ', '.join('`> **%s:**`' % l for l in missing))
    status = (header_field(text, 'Status') or '').split()[:1]
    status = status[0] if status else ''
    if status and status not in STATUSES:
        rep.fail('Status `%s` is not one of %s' % (status, ', '.join(STATUSES)))
    elif status and status != 'Generated':
        rep.fail('Status is %s — only Generated prompts are dispatched (resume an Applied one)' % status)
    branch = (header_field(text, 'Branch') or '').split()[:1]
    branch = branch[0] if branch else ''
    if branch and not re.match(r'^(feature|fix)/[a-z0-9][a-z0-9-]*$', branch):
        rep.fail('Branch `%s` is not feature/{kebab-name} or fix/{kebab-name}' % branch)
    model = (header_field(text, 'Recommended model') or '').split()[:1]
    model = model[0].lower() if model else ''
    if model and model not in TIERS:
        rep.fail('Recommended model must start with Light, Standard or Advanced (got `%s`)' % model)
    if header_field(text, 'Service') is None and not service:
        rep.fail('no `> **Service:**` line and the service could not be inferred from the file name')
    if repo is not None:
        if not repo:
            rep.fail('Target repo is empty')
        elif not os.path.isdir(os.path.join(repo, '.git')):
            rep.fail('Target repo is not a git repository here: %s' % repo)
    if not rep.fails:
        rep.ok('dispatch header complete (%s, %s, %s)' % (branch, service or '?', model.capitalize()))

    # -- size
    size = len(text.encode('utf-8'))
    if size > HARD_CAP:
        rep.fail('%d bytes — over the 12 KB cap; trim narrative, never contracts' % size)
    elif size > SOFT_CAP:
        rep.warn('%d bytes — over the 8 KB enhancement cap (allowed for a new module)' % size)
    else:
        rep.ok('%d bytes' % size)

    # -- hub paths in the body (after the header block)
    body_start = 0
    for m in re.finditer(r'^> \*\*[A-Za-z ]+:\*\*.*$', text, re.M):
        body_start = m.end()
    body = text[body_start:]
    hits = sorted({m.group(0) for m in HUB_PATH.finditer(body)})
    if hits:
        rep.fail('body names spec-hub files the implementing session cannot see: %s'
                 % ', '.join('`%s`' % h for h in hits[:6]))
    else:
        rep.ok('no spec-hub paths in the body')

    # -- design reference (needs no spec)
    check_design(rep, text, path, hub, service)

    if no_spec:
        return rep

    # -- contract rows vs. the service spec
    if not service:
        rep.fail('cannot check contracts without a service')
        return rep
    specs = spec_files(hub, service)
    if not specs:
        rep.fail('no spec for service `%s` (expected NN-%s.md in the hub)' % (service, service))
        return rep
    spec_text = ''
    for s in specs:
        with open(s, encoding='utf-8') as fh:
            spec_text += fh.read() + '\n'
    spec_rows = {norm_row(l) for l in spec_text.splitlines() if l.lstrip().startswith('|')}

    data_rows, header_rows, checked_sections = [], [], []
    for head, lines in sections(text):
        if not head or not CONTRACT_HEADING.search(head):
            continue
        checked_sections.append(head)
        for i, line in enumerate(lines):
            if not line.lstrip().startswith('|') or SEPARATOR_ROW.match(line):
                continue
            nxt = lines[i + 1] if i + 1 < len(lines) else ''
            (header_rows if SEPARATOR_ROW.match(nxt) else data_rows).append(line)
    if not checked_sections:
        rep.warn('no Schema / Endpoint / Naming / Contract section found — nothing to compare with the spec')
    elif not data_rows and not header_rows:
        rep.warn('no table rows under %s — contracts written as prose cannot be checked against the spec'
                 % ', '.join('`%s`' % h for h in checked_sections))
    else:
        bad = [l.strip() for l in data_rows if norm_row(l) not in spec_rows]
        if bad:
            rep.fail('%d of %d contract row(s) are not in the spec (%s) — fix the spec, then regenerate:'
                     % (len(bad), len(data_rows), ', '.join(os.path.relpath(s, hub) for s in specs)))
            for l in bad[:8]:
                rep.fail('    ' + (l if len(l) <= 120 else l[:117] + '…'))
        else:
            rep.ok('%d contract row(s) found verbatim in the spec' % len(data_rows))
        badh = [l.strip() for l in header_rows if norm_row(l) not in spec_rows]
        if badh:
            rep.warn('%d table header row(s) differ from the spec (copied tables keep their header)' % len(badh))

    # -- PENDING markers
    if branch.startswith('feature/') or not branch:
        markers = re.findall(r'<!--\s*PENDING:\s*([^>]*?)\s*-->', spec_text)
        if not markers:
            rep.fail('no `<!-- PENDING: … -->` marker in the spec — was the feature cascaded (2a)?')
        else:
            name = branch.split('/', 1)[1] if '/' in branch else ''
            if name and not any(name in m for m in markers):
                rep.warn('PENDING markers exist (%s) but none names `%s`'
                         % (', '.join('`%s`' % m for m in sorted(set(markers))[:4]), name))
            else:
                rep.ok('PENDING marker present in the spec')
    return rep


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument('--hub', required=True)
    ap.add_argument('--service', default='')
    ap.add_argument('--repo', default=None)
    ap.add_argument('--no-spec', action='store_true')
    ap.add_argument('prompts', nargs='+')
    a = ap.parse_args(argv)
    failed = 0
    for p in a.prompts:
        rep = check_prompt(p, a.hub, a.service, a.repo, a.no_spec)
        rep.emit()
        failed += 1 if rep.fails else 0
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
