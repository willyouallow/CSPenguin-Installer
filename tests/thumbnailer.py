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


def png_image(width, height, color, rows, *, bits=8, metadata=b'', interlaced=False):
    header = struct.pack('>IIBBBBB', width, height, bits, color, 0, 0, interlaced)
    png = b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', header) + metadata
    return png + chunk(b'IDAT', zlib.compress(rows)) + chunk(b'IEND', b'')


def preview(bits=8, comment=b'', width=1, height=1):
    pixel = b'\xff\x00\x00' if bits == 8 else b'\xff\xff\x00\x00\x00\x00'
    metadata = chunk(b'tEXt', b'Comment\0' + comment) if comment else b''
    rows = (b'\0' + pixel * width) * height
    return png_image(width, height, 2, rows, bits=bits, metadata=metadata)


def rgba_pixels(png, width):
    # Undo the output filters so the checks are independent of PNG compression.
    offset = 8
    packed = bytearray()
    while offset < len(png):
        length, name = struct.unpack_from('>I4s', png, offset)
        if name == b'IDAT':
            packed.extend(png[offset + 8:offset + 8 + length])
        offset += length + 12
    data = zlib.decompress(packed)
    stride = 4 * width
    prev = bytes(stride)
    result = bytearray()
    for start in range(0, len(data), stride + 1):
        kind = data[start]
        row = bytearray(data[start + 1:start + 1 + stride])
        for i, value in enumerate(row):
            left = row[i - 4] if i >= 4 else 0
            up = prev[i]
            corner = prev[i - 4] if i >= 4 else 0
            if kind == 4:
                p = left + up - corner
                predictor = min((left, up, corner), key=lambda v: abs(p - v))
            else:
                predictor = (0, left, up, (left + up) // 2)[kind]
            row[i] = (value + predictor) & 255
        result.extend(row)
        prev = row
    return result


class Thumbnails(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.binary = self.root / 'clip-thumbnailer'
        shipped = Path(__file__).resolve().parents[1] / 'patches/thumbnailer/clip-thumbnailer'
        shutil.copyfile(os.environ.get('THUMBNAILER', shipped), self.binary)
        self.binary.chmod(0o700)

    def extract(self, data, trailing=b'', *, other=None, page_size=4096,
                legacy=False, without_rowid=False):
        db = self.root / 'preview.db'
        conn = sqlite3.connect(db)
        with conn:
            conn.execute(f'PRAGMA page_size={page_size}')
            if other is not None:
                conn.execute('CREATE TABLE Other (ImageData BLOB)')
                conn.execute('INSERT INTO Other VALUES (?)', (other,))
            table = 'Preview' if legacy else 'CanvasPreview'
            suffix = ' WITHOUT ROWID' if without_rowid else ''
            conn.execute(f'CREATE TABLE {table} (Id INTEGER PRIMARY KEY, ImageData BLOB){suffix}')
            conn.execute(f'INSERT INTO {table} VALUES (42, ?)', (data,))
        conn.close()
        path = self.root / 'test file.clip'
        path.write_bytes(b'CSFCHUNK' + db.read_bytes() + trailing)
        output = self.root / 'output.png'
        result = subprocess.run([self.binary, path, output], env={**os.environ, 'TMPDIR': str(self.root)},
                                timeout=10, capture_output=True, text=True)
        self.assertEqual(list(self.root.glob('*.db')), [db])
        return result, output

    def check_pixels(self, data, width, height, expected, **options):
        result, output = self.extract(data, **options)
        self.assertEqual(result.returncode, 0, result.stderr)
        png = output.read_bytes()
        self.assertEqual(png[:8], b'\x89PNG\r\n\x1a\n')
        self.assertEqual(struct.unpack_from('>IIBBBBB', png, 16), (width, height, 8, 6, 0, 0, 0))
        self.assertEqual(rgba_pixels(png, width), expected)

    def check_red(self, data, **options):
        self.check_pixels(data, 1, 1, b'\xff\x00\x00\xff', **options)

    def check_invalid(self, data, **options):
        result, output = self.extract(data, **options)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertFalse(output.exists())
        return result.stderr

    def test_rgb(self):
        self.check_red(preview())

    def test_rgb16(self):
        self.check_red(preview(bits=16))

    def test_rgba16(self):
        data = png_image(1, 1, 6, b'\0\x12\xff\x34\x00\x56\x98\x78\x12', bits=16)
        self.check_pixels(data, 1, 1, b'\x12\x34\x56\x78')

    def test_rgba_no_resize(self):
        pixels = b'\x11\x22\x33\x00\x44\x55\x66\x88'
        self.check_pixels(png_image(2, 1, 6, b'\0' + pixels), 2, 1, pixels)

    def test_grayscale(self):
        data = png_image(2, 1, 0, b'\0\x1f', bits=4)
        self.check_pixels(data, 2, 1, b'\x11\x11\x11\xff' + b'\xff' * 4)

    def test_grayscale_alpha(self):
        self.check_pixels(png_image(1, 1, 4, b'\0\x12\x34'), 1, 1, b'\x12\x12\x12\x34')

    def test_palette_transparency(self):
        metadata = chunk(b'PLTE', b'\x12\x34\x56\x78\x9a\xbc') + chunk(b'tRNS', b'\x80')
        data = png_image(2, 1, 3, b'\0\x40', bits=1, metadata=metadata)
        self.check_pixels(data, 2, 1, b'\x12\x34\x56\x80\x78\x9a\xbc\xff')

    def test_interlaced(self):
        # Nonempty Adam7 passes of a 3x3 image, in transmission order.
        rows = b'\0\x01\0\x03\0\x07\x09\0\x02\0\x08\0\x04\x05\x06'
        data = png_image(3, 3, 0, rows, interlaced=True)
        self.check_pixels(data, 3, 3, b''.join(bytes([v, v, v, 255]) for v in range(1, 10)))

    def test_iend_in_metadata(self):
        self.check_red(preview(comment=b'IEND inside a comment'))

    def test_multiple_sqlite_pages(self):
        self.check_red(preview(comment=b'x' * 12400))

    def test_prefer_canvas_preview_to_unrelated_png(self):
        self.check_red(b'prefix' + preview(comment=b'x' * 3500), other=preview(width=3), page_size=512)

    def test_without_rowid(self):
        self.check_red(preview(comment=b'x' * 12400), without_rowid=True)

    def test_contiguous_png_in_other_schema(self):
        self.check_red(preview(), legacy=True, other=b'', page_size=65536)

    def test_scale_to_fit(self):
        result, output = self.extract(preview(width=512, height=128))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(struct.unpack_from('>II', output.read_bytes(), 16), (256, 64))

    def test_sample_fragmented_rgba(self):
        def pixel(x, y):
            return bytes((x & 255, y, x >> 8, (x + y) & 255))

        rows = b''.join(b'\0' + b''.join(pixel(x, y) for x in range(512)) for y in range(16))
        expected = b''.join(pixel(x, y) for y in range(0, 16, 2) for x in range(0, 512, 2))
        self.check_pixels(png_image(512, 16, 6, rows), 256, 8, expected, page_size=512)

    def test_sample_thin_rgb(self):
        rows = b''.join(bytes((0, y & 255, y >> 8, 0)) for y in range(384))
        sampled = (3 * i // 2 for i in range(256))
        expected = b''.join(bytes((y & 255, y >> 8, 0, 255)) for y in sampled)
        self.check_pixels(png_image(1, 384, 2, rows), 1, 256, expected)

    def test_missing_unsampled_last_row(self):
        self.check_invalid(png_image(1, 512, 2, b'\0\xff\x00\x00' * 511))

    def test_bad_idat_crc(self):
        data = bytearray(preview(width=1, height=512))
        data[-13] ^= 1  # Last byte of IDAT CRC, immediately before the IEND chunk.
        self.check_invalid(bytes(data))

    def test_oversized_preview(self):
        error = self.check_invalid(png_image(4096, 4097, 6, b''))
        self.assertIn('exceeds 64 MiB', error)

    def test_ignore_png_after_database(self):
        self.check_invalid(b'', trailing=preview())

    def test_missing_preview(self):
        self.check_invalid(b'')


if __name__ == '__main__':
    unittest.main()
