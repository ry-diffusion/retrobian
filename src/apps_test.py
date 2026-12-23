"""python3 src/apps_test.py (needs mtools)"""
import struct
import tempfile
import unittest
import zlib
from pathlib import Path

import apps


def sis(files):
    """A minimal single-language Symbian 6 package."""
    table = 0x50
    blob_at = table + 48 * len(files)
    lines, blob = b'', b''
    for dest, body in files:
        name, packed = dest.encode('utf-16-le'), zlib.compress(body)
        name_at = blob_at + len(blob)
        lines += struct.pack('<12I', 0, 0, 0, 0, 0, len(name), name_at, len(packed), name_at + len(name), len(body), 0, 0)
        blob += name + packed
    head = struct.pack('<4I9HIHHHHIII', 0, 0x10003A12, 0x10000419, 0, 0, 1, len(files), 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0)
    head = bytearray(head.ljust(table, b'\0'))
    struct.pack_into('<H', head, 0x24, 1)
    struct.pack_into('<I', head, 0x34, table)
    return bytes(head) + lines + blob


APP = ('!:\\system\\apps\\Demo\\Demo.app', b'code' * 100)


class Sis(unittest.TestCase):
    def test_reads_files(self):
        self.assertEqual(apps.read_sis(sis([APP])), {'system/apps/Demo/Demo.app': APP[1]})

    def test_refuses_paths_outside_the_card(self):
        for dest in ('!:\\..\\x', '!:\\', 'C:\\a\\\\b', '!:\\a:b'):
            with self.assertRaises(apps.AppError):
                apps.read_sis(sis([(dest, b'x')]))

    def test_refuses_damaged_and_foreign_files(self):
        for data in (b'', b'x' * 200, sis([APP])[:-5], struct.pack('<I', 0x10201A7A) + bytes(100)):
            with self.assertRaises(apps.AppError):
                apps.read_sis(data)


class CardTest(unittest.TestCase):
    def test_install_and_remove_keep_shared_files(self):
        with tempfile.TemporaryDirectory() as tmp:
            card = apps.Card(Path(tmp) / 'phone')
            for name in 'One', 'Two':
                card.install(name, {'System/Apps/%s/%s.app' % (name, name): b'a', 'System/Libs/shared.dll': b'b'})
            card.install('one', {'System/Apps/one/one.app': b'new', 'System/Libs/shared.dll': b'b'})
            self.assertEqual({n.lower() for n in card.installed()}, {'one', 'two'})
            card.remove(card.find('ONE'))
            card.run('mdir', '::/System/Libs/shared.dll')
            card.remove('Two')
            with self.assertRaises(apps.AppError):
                card.run('mdir', '::/System/Libs/shared.dll')
            self.assertEqual(card.installed(), {})


if __name__ == '__main__':
    unittest.main()
