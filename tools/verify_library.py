#!/usr/bin/env python3
"""Checks RawSlim's work from outside the app: compares every original with its copy in the photo library's own database.

    verify_library.py --journal journal.jsonl --before Photos.sqlite --after Photos.sqlite

--before is a copy of the database from before the originals were deleted (the same file as --after if nothing was deleted yet).
Only reads. Copy the database together with its -wal file, or merge that file first.
"""
import argparse, collections, json, sqlite3, struct, sys

FACTS = {  # name: (column, tolerance)
    'favorite': ('a.ZFAVORITE', 0), 'hidden': ('a.ZHIDDEN', 0), 'date': ('a.ZDATECREATED', 0.01), 'time zone': ('x.ZTIMEZONEOFFSET', 0),
    # In China iOS shifts ZLATITUDE and ZLONGITUDE by about 500 m to fit its map, some time after a photo arrives.
    # The place a photo really has starts ZLOCATIONDATA.
    'latitude': ('latitude(a.ZLOCATIONDATA)', 1e-5), 'longitude': ('longitude(a.ZLOCATIONDATA)', 1e-5), 'width': ('a.ZWIDTH', 0), 'height': ('a.ZHEIGHT', 0),
    'camera': ('e.ZCAMERAMODEL', 0), 'lens': ('e.ZLENSMODEL', 0), 'ISO': ('e.ZISO', 0), 'aperture': ('e.ZAPERTURE', 0.01),
    'focal length': ('e.ZFOCALLENGTH', 0.01), 'shutter': ('e.ZSHUTTERSPEED', 1e-3),
}


class Library:
    def __init__(self, path):
        self.db = sqlite3.connect(f'file:{path}?mode=ro', uri=True)
        for name, start in ('latitude', 0), ('longitude', 8):
            self.db.create_function(name, 1, lambda data, start=start: struct.unpack_from('<d', data, start)[0] if data else None)
        # Join tables carry entity numbers that change between iOS versions, so look the names up.
        self.members = next((t, *cols) for (t,) in self.db.execute("SELECT name FROM sqlite_master WHERE type='table' AND name GLOB 'Z_[0-9]*ASSETS'")
                            if (cols := self._columns(t)))

    def _columns(self, table):
        names = [r[1] for r in self.db.execute(f'PRAGMA table_info({table})')]
        album = [n for n in names if n.endswith('ALBUMS')]
        asset = [n for n in names if n.endswith('ASSETS') and 'FOK' not in n]
        return (album[0], asset[0]) if album and asset else None

    def assets(self):
        columns = ', '.join(c for c, _ in FACTS.values())
        rows = self.db.execute(f"""SELECT a.ZUUID, a.ZTRASHEDSTATE, x.ZORIGINALFILENAME, a.Z_PK, {columns} FROM ZASSET a
            JOIN ZADDITIONALASSETATTRIBUTES x ON x.Z_PK = a.ZADDITIONALATTRIBUTES LEFT JOIN ZEXTENDEDATTRIBUTES e ON e.Z_PK = a.ZEXTENDEDATTRIBUTES""")
        table, album, asset = self.members
        albums = collections.defaultdict(set)
        for pk, uuid in self.db.execute(f"""SELECT m.{asset}, g.ZUUID FROM {table} m JOIN ZGENERICALBUM g ON g.Z_PK = m.{album}
                WHERE g.ZKIND = 2 AND coalesce(g.ZTRASHEDSTATE, 0) = 0"""):
            albums[pk].add(uuid)
        return {r[0]: dict(trashed=r[1], name=r[2] or '', albums=albums[r[3]], **dict(zip(FACTS, r[4:]))) for r in rows}


def differences(original, copy):
    for name, (_, tolerance) in FACTS.items():
        a, b = original[name], copy[name]
        same = a == b or (isinstance(a, (int, float)) and isinstance(b, (int, float)) and abs(a - b) <= tolerance)
        if a is not None and not same:
            yield name, a, b
    if not original['albums'] <= copy['albums']:
        yield 'albums', len(original['albums']), len(original['albums'] & copy['albums'])
    if original['name'].rsplit('.', 1)[0] != copy['name'].rsplit('.', 1)[0]:
        yield 'file name', original['name'], copy['name']


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    for name in ('journal', 'before', 'after'):
        parser.add_argument('--' + name, required=True)
    args = parser.parse_args()
    entries = {}
    for line in open(args.journal, encoding='utf-8'):
        try:
            entry = json.loads(line)
        except ValueError:
            continue
        entries[entry['originalID']] = entry
    before, after = Library(args.before).assets(), Library(args.after).assets()
    states, problems, examples = collections.Counter(), collections.Counter(), collections.defaultdict(list)

    def report(kind, entry, detail=''):
        problems[kind] += 1
        examples[kind].append(f"{entry['filename']} {detail}")

    for entry in entries.values():
        states[entry['state']] += 1
        if entry['state'] not in ('verified', 'deleted'):
            continue
        old, new = entry['originalID'].split('/')[0], (entry.get('copyID') or '').split('/')[0]
        if old not in before:
            report('original not in the earlier database', entry)
        elif new not in after or after[new]['trashed']:
            report('COPY IS MISSING', entry)
        else:
            for name, a, b in differences(before[old], after[new]):
                report(name, entry, f'{a} -> {b}')
        gone = old not in after or after[old]['trashed']
        if entry['state'] == 'verified' and gone:
            report('original gone although the journal keeps it', entry)
        if entry['state'] == 'deleted' and not gone:
            report('original still there although the journal deleted it', entry)
    print('journal:', dict(states))
    copies = [e['copyID'] for e in entries.values() if e.get('copyID') and e['state'] in ('verified', 'deleted')]
    if len(copies) != len(set(copies)):
        problems['two originals share a copy'] += len(copies) - len(set(copies))
    for kind, count in problems.most_common():
        print(f'  {kind}: {count}, for example {examples[kind][:3]}')
    print('no differences' if not problems else f'{sum(problems.values())} differences')
    sys.exit(bool(problems))


if __name__ == '__main__':
    main()
