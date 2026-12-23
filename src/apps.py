"""Apps on the phone's memory card: unpacks .sis files, or takes an app built with the SDK.

The card is a disk image that the phone sees as E:. mtools reads and writes it.
apps/NAME.txt lists the files of each app, so removing one leaves nothing behind.
"""
import os
import re
import struct
import subprocess
import sys
import tempfile
import zlib
from pathlib import Path

SECTOR = 512
START = 63  # first sector of the partition
CARD_SECTORS = 64 * 2048

UID_EKA1_SIS = 0x10000419
FILE_COMPONENT, FILE_TEXT, FILE_NULL = 2, 1, 4
LINE_FILE, LINE_LANGUAGE_FILE = 0, 1


class AppError(Exception):
    pass


def card_path(dest):
    """'!:\\system\\apps\\x' -> 'system/apps/x'. Any drive goes to the card."""
    path = re.sub(r'^[A-Za-z!]:', '', dest).replace('\\', '/').strip('/')
    parts = path.split('/')
    if not path or any(p in ('', '.', '..') or re.search(r'[\x00-\x1f<>:"|?*]', p) for p in parts):
        raise AppError('unsafe path in the package: %r' % dest)
    return path


def read_sis(data):
    """Returns {path on the card: contents} for a Symbian 6/7/8 package, in its first language."""
    try:
        return _read_sis(data)
    except (struct.error, zlib.error, UnicodeDecodeError) as e:
        raise AppError('damaged .sis file (%s)' % e)


def _read_sis(data):
    u32 = lambda at: struct.unpack_from('<I', data, at)[0]
    u16 = lambda at: struct.unpack_from('<H', data, at)[0]
    if u32(0) == 0x10201A7A:
        raise AppError('this package is for Symbian 9 (S60 3rd Edition or later); the phone runs Symbian 7')
    if u32(8) != UID_EKA1_SIS:
        raise AppError('not a .sis file')
    languages, count, options = u16(0x12), u16(0x14), u16(0x24)
    unicode_names, stored = options & 1, options & 8

    def text(at):
        length, pointer = u32(at), u32(at + 4)
        raw = data[pointer:pointer + length]
        return raw.decode('utf-16-le' if unicode_names else 'cp1252')

    files, at = {}, u32(0x34)
    for _ in range(count):
        line = u32(at)
        if line not in (LINE_FILE, LINE_LANGUAGE_FILE):
            # shortcut: no install options or conditions, evaluate them if a needed app has them
            raise AppError('this package asks questions during the installation, which is not supported yet')
        n = languages if line == LINE_LANGUAGE_FILE else 1
        kind, dest = u32(at + 4), at + 20
        sizes, pointers, full_sizes = at + 28, at + 28 + 4 * n, at + 28 + 8 * n
        at += 28 + 12 * n + 8
        if kind in (FILE_TEXT, FILE_NULL):
            continue
        body = data[u32(pointers):u32(pointers) + u32(sizes)]
        if len(body) != u32(sizes):
            raise AppError('damaged .sis file (it ends too early)')
        if not stored:
            body = zlib.decompress(body)
        if len(body) != u32(full_sizes):
            raise AppError('damaged .sis file (wrong size inside)')
        if kind == FILE_COMPONENT:
            files.update(read_sis(body))
        else:
            files[card_path(text(dest))] = body
    if not files:
        raise AppError('the package has no files')
    return files


def read_built(root, name):
    """The files of an app that the SDK in use has built."""
    epoc = root / 'sdks/current/epoc32'
    app = epoc / 'release/armi/urel' / (name.lower() + '.app')
    if not app.is_file():
        raise AppError('%s is neither a .sis file nor an app built with the SDK in use' % name)
    files = {'System/Apps/%s/%s.app' % (name, name): app.read_bytes()}
    resources = epoc / 'data/z/system/apps' / name.lower()
    if resources.is_dir():
        for f in sorted(resources.iterdir()):
            if f.is_file():
                files['System/Apps/%s/%s' % (name, f.name)] = f.read_bytes()
    return files


def app_name(files, fallback):
    for path in files:
        m = re.fullmatch(r'system/apps/([^/]+)/[^/]+\.app', path, re.I)
        if m:
            return m[1]
    return fallback


class Card:
    def __init__(self, phone):
        self.image = phone / 'card.img'
        self.lists = phone / 'apps'

    def run(self, tool, *args):
        r = subprocess.run([tool, '-i', '%s@@%d' % (self.image, START * SECTOR), *args],
                           capture_output=True, text=True, stdin=subprocess.DEVNULL)
        if r.returncode:
            raise AppError('%s: %s' % (tool, r.stderr.strip()))

    def create(self):
        if self.image.exists():
            return
        self.image.parent.mkdir(parents=True, exist_ok=True)
        new = self.image.with_suffix('.new')
        entry = struct.pack('<B3sB3sII', 0, b'\1\1\0', 6, b'\xfe\xff\xff', START, CARD_SECTORS - START)
        with open(new, 'wb') as f:
            f.write(b'\0' * 0x1BE + entry + b'\0' * 48 + b'\x55\xaa')
            f.truncate(CARD_SECTORS * SECTOR)
        image, self.image = self.image, new
        self.run('mformat', '-H', str(START), '-T', str(CARD_SECTORS - START), '-h', '16', '-s', '63', '-v', 'RETROBIAN', '::')
        self.image = new.rename(image)

    def installed(self):
        return {p.stem: p.read_text().splitlines() for p in sorted(self.lists.glob('*.txt'))}

    def find(self, name):
        for known in self.installed():
            if known.lower() == name.lower():
                return known
        return None

    def install(self, name, files):
        self.create()
        old = self.find(name)
        if old:
            self.remove(old)
        self.lists.mkdir(exist_ok=True)
        # listed before copying, so an interrupted installation can still be removed
        (self.lists / (name + '.txt')).write_text('\n'.join(files) + '\n')
        with tempfile.TemporaryDirectory() as tmp:
            for path, body in files.items():
                f = Path(tmp) / path
                f.parent.mkdir(parents=True, exist_ok=True)
                f.write_bytes(body)
            self.run('mcopy', '-s', '-o', '-D', 'o', *map(str, sorted(Path(tmp).iterdir())), '::/')

    def remove(self, name):
        apps = self.installed()
        shared = {f.lower() for other, files in apps.items() if other != name for f in files}
        for f in apps[name]:
            m = re.match(r'system/apps/([^/]+)/', f, re.I)
            if f.lower() in shared:
                continue
            if m and m[1].lower() == name.lower():
                continue  # goes with the folder
            self.delete('mdel', f)
        self.delete('mdeltree', 'System/Apps/' + name)
        (self.lists / (name + '.txt')).unlink()

    def delete(self, tool, path):
        try:
            self.run(tool, '::/' + path)
        except AppError as e:
            if 'not found' not in str(e).lower():
                raise


def main(args):
    root = Path(os.environ['RETROBIAN_HOME'])
    card = Card(root / 'phones' / os.environ['RETROBIAN_PHONE'])
    command = args[0] if args else 'list'
    if command == 'list' and len(args) <= 1:
        apps = card.installed()
        for name, files in apps.items():
            print(' %-24s %d files' % (name, len(files)))
        if not apps:
            print('No apps yet. Install one with: retrobian app install FILE.sis')
    elif command == 'install' and len(args) == 2:
        target = Path(args[1])
        if target.is_file():
            files = read_sis(target.read_bytes())
            name = app_name(files, target.stem)
        else:
            name = args[1]
            if not re.fullmatch(r'\w[\w -]*', name):
                raise AppError('%s not found' % name)
            files = read_built(root, name)
        print('==> Installing %s' % name, flush=True)
        card.install(name, files)
        print('==> %s installed' % name)
    elif command == 'remove' and len(args) == 2:
        name = card.find(args[1])
        if not name:
            raise AppError('%s is not installed; see: retrobian app list' % args[1])
        card.remove(name)
        print('==> %s removed' % name)
    else:
        raise AppError('usage: app list | install APP | remove APP')


if __name__ == '__main__':
    try:
        main(sys.argv[1:])
    except (AppError, OSError) as e:
        sys.exit('error: %s' % e)
