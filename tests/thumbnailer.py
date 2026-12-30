"""Exercise the shipped thumbnailer using synthetic CLIP previews."""

import os
from pathlib import Path
import shutil
import sqlite3
import struct
import subprocess
import tempfile
import unittest
import zlib


def chunk(name, data):
    return (struct.pack('>I', len(data)) + name + data
            + struct.pack('>I', zlib.crc32(name + data)))


def preview(bits=8, comment=b'', width=1, height=1):
    header = struct.pack('>IIBBBBB', width, height, bits, 2, 0, 0, 0)
    pixel = b'\xff\x00\x00' if bits == 8 else b'\xff\xff\x00\x00\x00\x00'
    png = b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', header)
    if comment:
        png += chunk(b'tEXt', b'Comment\0' + comment)
    rows = (b'\0' + pixel * width) * height
    return png + chunk(b'IDAT', zlib.compress(rows)) + chunk(b'IEND', b'')


class Thumbnails(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.binary = self.root / 'clip-thumbnailer'
        shipped = Path(__file__).resolve().parents[1] / 'patches/thumbnailer/clip-thumbnailer'
        shutil.copyfile(os.environ.get('THUMBNAILER', shipped), self.binary)
        self.binary.chmod(0o700)

    def extract(self, data, trailing=b''):
        db = self.root / 'preview.db'
        conn = sqlite3.connect(db)
        with conn:
            conn.execute('CREATE TABLE CanvasPreview (ImageData BLOB)')
            conn.execute('INSERT INTO CanvasPreview VALUES (?)', (data,))
        conn.close()
        path = self.root / 'test file.clip'
        path.write_bytes(b'CSFCHUNK' + db.read_bytes() + trailing)
        output = self.root / 'output.png'
        result = subprocess.run([self.binary, path, output], env={**os.environ, 'TMPDIR': str(self.root)},
                                timeout=10, capture_output=True, text=True)
        self.assertEqual(list(self.root.glob('*.db')), [db])
        return result, output

    def check_red(self, data):
        result, output = self.extract(data)
        self.assertEqual(result.returncode, 0, result.stderr)
        png = output.read_bytes()
        self.assertEqual(png[:8], b'\x89PNG\r\n\x1a\n')
        self.assertEqual(struct.unpack_from('>IIBB', png, 16), (1, 1, 8, 6))
        # The first pixel of the first row has no neighbours for any PNG filter.
        row = zlib.decompress(png[png.index(b'IDAT') + 4:])
        self.assertEqual(row[1:], b'\xff\x00\x00\xff')

    def test_rgb(self):
        self.check_red(preview())

    def test_rgb16(self):
        self.check_red(preview(bits=16))

    def test_iend_in_metadata(self):
        self.check_red(preview(comment=b'IEND inside a comment'))

    def test_multiple_sqlite_pages(self):
        self.check_red(preview(comment=b'x' * 12400))

    def test_scale_to_fit(self):
        result, output = self.extract(preview(width=512, height=128))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(struct.unpack_from('>II', output.read_bytes(), 16), (256, 64))

    def test_ignore_png_after_database(self):
        result, output = self.extract(b'', trailing=preview())
        self.assertEqual(result.returncode, 1)
        self.assertFalse(output.exists())

    def test_missing_preview(self):
        result, output = self.extract(b'')
        self.assertEqual(result.returncode, 1)
        self.assertFalse(output.exists())


if __name__ == '__main__':
    unittest.main()
