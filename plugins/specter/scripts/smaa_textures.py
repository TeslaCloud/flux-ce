#!/usr/bin/env python3
"""Computes the two lookup textures of SMAA 1x without diagonal detection and writes the Lua file
that carries them to the clients, plugin/lib/cl_smaa_textures.lua of the Specter plugin.

    smaa_textures.py                  writes plugin/lib/cl_smaa_textures.lua
    smaa_textures.py --check          writes nothing; exits with 1 when that file is not what the
                                      script writes, with 0 when it is
    smaa_textures.py --output FILE    writes FILE instead; with --check, compares FILE

Run it from the root of the repository as `python3 plugins/specter/scripts/smaa_textures.py`; it
finds the plugin from its own path, so it works from any folder.

- The area texture, 80 x 80: for each of the 16 combinations of crossing edges at the two ends of
  an orthogonal edge line, a 16 x 16 tile of the areas the revectorized line covers in the pixel,
  red and green on the two sides of the edge, for the distances to the left (x) and to the right
  (y) in the tile, stored squared (the texel n holds the distance n * n). The tiles sit in a grid
  of 5 x 5, at the column and row EDGES_ORTHO gives for each pattern. Only subsample offset 0,
  which SMAA 1x reads.
- The search texture, 64 x 16: how many pixels the last step of a search to the left (x up to 32)
  or to the right (x from 33) adds, times 127, looked up by the value a bilinear fetch of the edge
  texture returns.

Both are 8-bit RGBA PNGs, not interlaced, with the chunks IHDR, IDAT and IEND only: the areas in
red and green, the search value in red, every other color channel 0 and alpha 255. The deflate
stream inside IDAT is produced by the script (fixed Huffman codes, greedy LZ77 matching, one PNG
filter type for all rows), so the bytes depend on no zlib build and two runs on any machine write
the same file; zlib only checks that the stream decodes to the scanlines. The `hash` of each
texture is the first 8 hexadecimal digits of the SHA-256 of its PNG bytes.

Derived work: its notice is in thirdparty_copyright.md of the Specter plugin.
"""

import argparse
import base64
import hashlib
import os
import struct
import sys
import textwrap
import zlib
from math import copysign, modf, sqrt
from pathlib import Path

PLUGIN = Path(__file__).resolve().parent.parent
OUTPUT = PLUGIN / 'plugin' / 'lib' / 'cl_smaa_textures.lua'
COMMAND = 'python3 plugins/specter/scripts/smaa_textures.py'
LINE_LENGTH = 100
COMMENT_LENGTH = 100

SIZE_ORTHO = 16
SMOOTH_MAX_DISTANCE = 32
EDGES_ORTHO = [(0, 0), (3, 0), (0, 3), (3, 3), (1, 0), (4, 0), (1, 3), (4, 3),
               (0, 1), (3, 1), (0, 4), (3, 4), (1, 1), (4, 1), (1, 4), (4, 4)]

SEARCH_STEP = 0.03125
SEARCH_CROP = (0, 17, 64, 33)

PNG_SIGNATURE = b'\x89PNG\r\n\x1a\n'
ZLIB_HEADER = b'\x78\x01'
WINDOW = 32768
MIN_MATCH = 3
MAX_MATCH = 258
LENGTH_BASES = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115,
                131, 163, 195, 227, 258]
LENGTH_EXTRA = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
DISTANCE_BASES = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537,
                  2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
DISTANCE_EXTRA = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]


def fail(message):
    print('smaa_textures.py: ' + message, file=sys.stderr)
    sys.exit(2)


def to_byte(value):
    """Maps 0..1 to 0..255 by truncation."""
    return int(255.0 * value)


def lerp(a, b, p):
    return a + (b - a) * p


def saturate(value):
    return min(max(value, 0.0), 1.0)


def smooth_area(d, a1, a2):
    """Rounds the corners of short U patterns: the square root of the areas blended toward the
    areas themselves as the length d of the line reaches SMOOTH_MAX_DISTANCE."""
    b1 = tuple(sqrt(v * 2.0) * 0.5 for v in a1)
    b2 = tuple(sqrt(v * 2.0) * 0.5 for v in a2)
    p = saturate(d / float(SMOOTH_MAX_DISTANCE))

    return tuple(lerp(b, a, p) for b, a in zip(b1, a1)), tuple(lerp(b, a, p) for b, a in zip(b2, a2))


def area(p1, p2, x):
    """Returns the areas between the line p1 -> p2 and the edge in the pixel x .. x + 1, the one
    below the edge first: a trapezoid when the line does not cross the edge inside the pixel, two
    triangles when it does, nothing when the pixel is outside the line."""
    d = p2[0] - p1[0], p2[1] - p1[1]
    x1 = float(x)
    x2 = x + 1.0
    y1 = p1[1] + d[1] * (x1 - p1[0]) / d[0]
    y2 = p1[1] + d[1] * (x2 - p1[0]) / d[0]
    inside = (x1 >= p1[0] and x1 < p2[0]) or (x2 > p1[0] and x2 <= p2[0])

    if not inside:
        return 0.0, 0.0

    if copysign(1.0, y1) == copysign(1.0, y2) or abs(y1) < 1e-4 or abs(y2) < 1e-4:
        a = (y1 + y2) / 2.0

        return (abs(a), 0.0) if a < 0.0 else (0.0, abs(a))

    crossing = -p1[1] * d[0] / d[1] + p1[0]
    a1 = y1 * modf(crossing)[0] / 2.0 if crossing > p1[0] else 0.0
    a2 = y2 * (1.0 - modf(crossing)[0]) / 2.0 if crossing < p2[0] else 0.0
    a = a1 if abs(a1) > abs(a2) else -a2

    return (abs(a1), abs(a2)) if a < 0.0 else (abs(a2), abs(a1))


def area_ortho(pattern, left, right):
    """Returns the two areas of a pattern for the distances to the left and to the right, at
    subsample offset 0. The bits of the pattern are the crossing edges: bit 0 down at the left end,
    bit 1 down at the right end, bit 2 up at the left end, bit 3 up at the right end. The line runs
    from the height of a crossing edge (o1 up, o2 down) at an end to the middle of the line or to
    the other end. When each end has a crossing edge both ways or none (patterns 0, 5, 10, 15),
    nothing is filtered; an L pattern is filtered only on the half of the line at its crossing
    edge, so that it meets pattern 0; at offset 0 the Z patterns 6 and 9 are the straight line from
    one end to the other."""
    d = left + right + 1
    o1 = 0.5
    o2 = -0.5

    if pattern in (0, 5, 10, 15):
        return 0.0, 0.0

    if pattern == 1:
        return area((0.0, o2), (d / 2.0, 0.0), left) if left <= right else (0.0, 0.0)

    if pattern == 2:
        return area((d / 2.0, 0.0), (d, o2), left) if left >= right else (0.0, 0.0)

    if pattern == 3:
        a1, a2 = smooth_area(d, area((0.0, o2), (d / 2.0, 0.0), left), area((d / 2.0, 0.0), (d, o2), left))

        return a1[0] + a2[0], a1[1] + a2[1]

    if pattern == 4:
        return area((0.0, o1), (d / 2.0, 0.0), left) if left <= right else (0.0, 0.0)

    if pattern in (6, 7, 14):
        return area((0.0, o1), (d, o2), left)

    if pattern == 8:
        return area((d / 2.0, 0.0), (d, o1), left) if left >= right else (0.0, 0.0)

    if pattern in (9, 11, 13):
        return area((0.0, o2), (d, o1), left)

    if pattern == 12:
        a1, a2 = smooth_area(d, area((0.0, o1), (d / 2.0, 0.0), left), area((d / 2.0, 0.0), (d, o1), left))

        return a1[0] + a2[0], a1[1] + a2[1]

    raise ValueError('no orthogonal pattern %r' % pattern)


def build_area():
    """Returns the area texture as rows of (red, green) pairs. The tile of a pattern holds at
    (left, right) the areas for the distances left * left and right * right. Fails when an area
    is above 127 (an area of 0.5, the geometric ceiling; the largest is 126): the weights pass keeps
    1 minus an area in alpha, which this keeps at 128/255 or more, and a pass writes no alpha of 0."""
    size = 5 * SIZE_ORTHO
    texture = [[(0, 0)] * size for _ in range(size)]

    for pattern, (ex, ey) in enumerate(EDGES_ORTHO):
        for left in range(SIZE_ORTHO):
            for right in range(SIZE_ORTHO):
                a = area_ortho(pattern, left * left, right * right)
                texture[SIZE_ORTHO * ey + right][SIZE_ORTHO * ex + left] = (to_byte(a[0]), to_byte(a[1]))

    largest = max(max(texel) for row in texture for texel in row)

    if largest > 127:
        fail('an area of the area texture is %d of 255, above the 127 that keeps the alpha the weights pass '
             'stores, 1 minus the area, at 128/255 or more' % largest)

    return texture


def bilinear(e):
    """Returns what a bilinear fetch at (-0.25, -0.125) from the pixel e[3] reads when the pixels
    e[0] (top left), e[1] (top right), e[2] (left) and e[3] hold the edges e."""
    a = lerp(e[0], e[1], 1.0 - 0.25)
    b = lerp(e[2], e[3], 1.0 - 0.25)

    return lerp(a, b, 1.0 - 0.125)


def delta_left(left, top):
    """The pixels the last step of a search to the left adds: one when there is an edge, two when
    the next pixel also has one and no crossing edge stops the line."""
    d = 0

    if top[3] == 1:
        d += 1

    if d == 1 and top[2] == 1 and left[1] != 1 and left[3] != 1:
        d += 1

    return d


def delta_right(left, top):
    """The pixels the last step of a search to the right adds; crossing edges stop it one pixel
    sooner than to the left."""
    d = 0

    if top[3] == 1 and left[1] != 1 and left[3] != 1:
        d += 1

    if d == 1 and top[2] == 1 and left[0] != 1 and left[2] != 1:
        d += 1

    return d


def build_search():
    """Returns the search texture as rows of values: the deltas of every combination of edges
    that a fetch value stands for (the reverse lookup of `bilinear`), to the left at x and to the
    right at 33 + x of a 66 x 33 image, cropped to SEARCH_CROP and flipped vertically."""
    edge = {}

    for bits in range(16):
        e = [bits >> 3 & 1, bits >> 2 & 1, bits >> 1 & 1, bits & 1]
        edge[bilinear(e)] = e

    image = [[0] * 66 for _ in range(33)]

    for x in range(33):
        for y in range(33):
            texcoord = SEARCH_STEP * x, SEARCH_STEP * y

            if texcoord[0] in edge and texcoord[1] in edge:
                edges = edge[texcoord[0]], edge[texcoord[1]]
                image[y][x] = 127 * delta_left(*edges)
                image[y][33 + x] = 127 * delta_right(*edges)

    x0, y0, x1, y1 = SEARCH_CROP

    return [row[x0:x1] for row in reversed(image[y0:y1])]


def rgba_rows(rows):
    """Returns the scanlines of an RGBA image whose pixels are given as tuples of their first color
    channels; the other color channels are 0, alpha 255."""
    return [b''.join(bytes(pixel) + bytes(3 - len(pixel)) + b'\xff' for pixel in row) for row in rows]


class BitWriter:
    """Packs bits least significant first, as deflate stores them."""

    def __init__(self):
        self.out = bytearray()
        self.value = 0
        self.count = 0

    def write(self, value, count):
        self.value |= value << self.count
        self.count += count

        while self.count >= 8:
            self.out.append(self.value & 0xFF)
            self.value >>= 8
            self.count -= 8

    def write_code(self, code, count):
        """Writes a Huffman code, which deflate stores most significant bit first."""
        self.write(int(format(code, '0%db' % count)[::-1], 2), count)

    def finish(self):
        if self.count:
            self.out.append(self.value & 0xFF)

        return bytes(self.out)


def write_literal(writer, symbol):
    """Writes a literal or length symbol with the fixed Huffman code of deflate."""
    if symbol < 144:
        writer.write_code(0x30 + symbol, 8)
    elif symbol < 256:
        writer.write_code(0x190 + symbol - 144, 9)
    elif symbol < 280:
        writer.write_code(symbol - 256, 7)
    else:
        writer.write_code(0xC0 + symbol - 280, 8)


def write_match(writer, length, distance):
    code = max(i for i, base in enumerate(LENGTH_BASES) if base <= length)
    write_literal(writer, 257 + code)
    writer.write(length - LENGTH_BASES[code], LENGTH_EXTRA[code])
    code = max(i for i, base in enumerate(DISTANCE_BASES) if base <= distance)
    writer.write_code(code, 5)
    writer.write(distance - DISTANCE_BASES[code], DISTANCE_EXTRA[code])


def longest_match(data, position, candidates):
    """Returns the length and the distance of the longest earlier match at the position, the
    nearest one of equal length; a length below MIN_MATCH means none."""
    best_length, best_distance = 0, 0
    limit = min(MAX_MATCH, len(data) - position)

    for start in reversed(candidates):
        distance = position - start

        if distance > WINDOW:
            break

        length = 0

        while length < limit and data[start + length] == data[position + length]:
            length += 1

        if length > best_length:
            best_length, best_distance = length, distance

            if length == limit:
                break

    return best_length, best_distance


def deflate(data):
    """Returns a zlib stream of the data: one final deflate block with the fixed Huffman codes,
    filled by greedy matching over every earlier position with the same three bytes."""
    writer = BitWriter()
    writer.write(1, 1)
    writer.write(1, 2)
    chains = {}
    position = 0

    while position < len(data):
        key = data[position:position + MIN_MATCH]
        candidates = chains.setdefault(key, [])
        length, distance = longest_match(data, position, candidates) if len(key) == MIN_MATCH else (0, 0)
        step = length if length >= MIN_MATCH else 1

        if step == 1:
            write_literal(writer, data[position])
        else:
            write_match(writer, length, distance)

        for covered in range(position, position + step):
            chains.setdefault(data[covered:covered + MIN_MATCH], []).append(covered)

        position += step

    write_literal(writer, 256)

    return ZLIB_HEADER + writer.finish() + struct.pack('>I', zlib.adler32(data))


def paeth(a, b, c):
    p = a + b - c
    pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)

    if pa <= pb and pa <= pc:
        return a

    return b if pb <= pc else c


def filter_row(kind, row, previous):
    """Returns the scanline filtered with a PNG filter type (0 none, 1 sub, 2 up, 3 average,
    4 Paeth) over 4-byte pixels."""
    out = bytearray(len(row))

    for i, value in enumerate(row):
        left = row[i - 4] if i >= 4 else 0
        up = previous[i]
        corner = previous[i - 4] if i >= 4 else 0
        predictor = (0, left, up, (left + up) // 2, paeth(left, up, corner))[kind]
        out[i] = (value - predictor) & 0xFF

    return bytes([kind]) + bytes(out)


def filtered(rows, kind):
    """Returns the scanlines filtered with one filter type."""
    previous = bytes(len(rows[0]))
    out = []

    for row in rows:
        out.append(filter_row(kind, row, previous))
        previous = row

    return b''.join(out)


def chunk(kind, data):
    return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data))


def png(rows):
    """Returns the PNG file of RGBA scanlines, every row filtered with the filter type that gives
    the shortest stream, the lowest type on a tie; every stream is checked to decode to its
    scanlines."""
    streams = []

    for kind in range(5):
        raw = filtered(rows, kind)
        stream = deflate(raw)

        if zlib.decompress(stream) != raw:
            fail('self-test: the deflate stream of filter type %d does not decode to the scanlines' % kind)

        streams.append(stream)

    header = struct.pack('>IIBBBBB', len(rows[0]) // 4, len(rows), 8, 6, 0, 0, 0)
    stream = min(streams, key=len)

    return PNG_SIGNATURE + chunk(b'IHDR', header) + chunk(b'IDAT', stream) + chunk(b'IEND', b'')


def lua_entry(key, rows, data):
    encoded = base64.b64encode(data).decode()
    lines = '\n'.join(encoded[i:i + LINE_LENGTH] for i in range(0, len(encoded), LINE_LENGTH))
    digest = hashlib.sha256(data).hexdigest()[:8]

    return (
        '  %s = {\n'
        '    width = %d,\n'
        '    height = %d,\n'
        "    hash = '%s',\n"
        '    png = [[\n'
        '%s\n'
        ']]\n'
        '  }'
    ) % (key, len(rows[0]) // 4, len(rows), digest, lines)


def doc_block(text):
    lines = textwrap.wrap(text, COMMENT_LENGTH - 3, break_on_hyphens=False)

    return '\n'.join(['--- ' + lines[0]] + ['-- ' + line for line in lines[1:]])


def lua_file(entries):
    summary = (
        'The lookup textures of SMAA 1x without diagonal detection, as 8-bit RGBA PNG files. The area texture holds, '
        'for every combination of crossing edges at the ends of an orthogonal edge line and the distances to them, '
        'the areas the smoothed line covers in the pixel (subsample offset 0); the search texture holds how many '
        'pixels the last step of an edge search adds. Generated by `scripts/smaa_textures.py` of the plugin; do not '
        'edit, regenerate it from the root of the repository with `%s`. Derived work: its notice is in '
        '`thirdparty_copyright.md` of the plugin.'
    ) % COMMAND
    fields = (
        'The two lookup textures of SMAA, `area` and `search`. Each has `width` and `height` in pixels, `hash`, the '
        'first 8 hexadecimal digits of the SHA-256 of its PNG bytes, and `png`, the PNG file as base64 broken into '
        'lines (strip the whitespace before decoding). The area texture holds the areas on the two sides of the '
        'edge in red and green, blue 0; the search texture its value in red, green and blue 0; alpha is 255.'
    )

    return (
        '%s\n'
        '\n'
        'if !Specter then\n'
        "  PLUGIN:set_global('Specter')\n"
        'end\n'
        '\n'
        '%s\n'
        'Specter.smaa_textures = {\n'
        '%s\n'
        '}\n'
    ) % (doc_block(summary), doc_block(fields), ',\n'.join(entries))


def build():
    textures = [('area', rgba_rows(build_area())),
                ('search', rgba_rows([[(value,) for value in row] for row in build_search()]))]
    entries = []

    for key, rows in textures:
        data = png(rows)
        print('%s texture %d x %d, %d bytes as PNG' % (key, len(rows[0]) // 4, len(rows), len(data)))
        entries.append(lua_entry(key, rows, data))

    return lua_file(entries)


def main():
    parser = argparse.ArgumentParser(description='Writes the lookup textures of SMAA for the Specter plugin.')
    parser.add_argument('--output', help='generated Lua file (default: plugin/lib/cl_smaa_textures.lua)')
    parser.add_argument('--check', action='store_true', help='exit with 1 when the generated file is stale')
    arguments = parser.parse_args()

    output = Path(arguments.output) if arguments.output else OUTPUT
    content = build()
    shown = os.path.relpath(output)

    if arguments.check:
        if not output.exists() or output.read_text() != content:
            print('%s does not match the textures the script computes; regenerate it' % shown)
            sys.exit(1)

        print('%s is up to date' % shown)
        return

    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(content, newline='\n')
    print('wrote %s (%d bytes)' % (shown, len(content.encode())))


if __name__ == '__main__':
    main()
