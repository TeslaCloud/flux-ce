#!/usr/bin/env python3
"""Compiles the shaders of an owner (a plugin, a schema, a package or Shadow itself) and writes
the Lua file that delivers them to the clients.

    build.py                      Shadow: shaders/ to lib/cl_shaders.lua, namespace shadow
    build.py plugins/specter      a plugin: shaders/ to plugin/lib/cl_shaders.lua, namespace
                                  the plugin id (the name of the folder)
    build.py ~/code/hl2rp         a schema checkout: shaders/ to schema/lib/cl_shaders.lua,
                                  namespace the schema id (the <id>.txt next to <id>.yml)
    build.py packages/foo         a package: shaders/ to lib/cl_shaders.lua, namespace the
                                  name of the folder
    build.py [owner] --shaders DIR --output FILE --namespace ID
                                  any other layout; the options override what the owner implies

Every <name>_ps20b.hlsl and <name>_vs20.hlsl at the top of the shaders folder is compiled with
vkd3d-compiler (from PATH, else through `nix shell nixpkgs#vkd3d`) to ps_2_b / vs_2_0 bytecode
and wrapped in a Valve compiled shader (.vcs) file, which the generated file carries as base64
under the key <name>_<suffix>, together with a hash taken over all bytecode. The generated file
registers them with `Shadow.register_shaders(namespace, build)`, and the client packs them into a
GMA archive when it mounts them. Sources compile in a temporary folder that holds the *.h files
of Shadow's shaders folder with the owner's folder copied over them, so `#include "gamma.h"`
works from any owner and a file of the same name in the owner's folder wins; nothing is written
into a source folder. With --check, nothing is written and the exit code is 1 when the generated
file does not match what the sources produce; a failed build exits with 2.

A shader fails the build when it goes beyond its profile: ps_2_b has 512 instruction slots and the
float constant registers c0 to c31, vs_2_0 256 instruction slots and c0 to c255, both 16 integer
(i#) and 16 boolean (b#) constant registers. The count of constant registers printed with every
shader is the highest float register it declares or reads, plus 1; a read through the address
register counts its base. vkd3d gives every literal a def register next to the registers of the
uniforms, and reuses one only when an earlier def holds the same value in as many lanes, so a
pixel shader with many literals reaches c31 long before 512 instructions. A literal takes no
register of its own when it comes after a wider one of the same value (write the widest use
first) or when it is a lane of a vector literal that an earlier instruction reads whole.
"""

import argparse
import base64
import hashlib
import lzma
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import textwrap
import zlib
from pathlib import Path

PACKAGE = Path(__file__).resolve().parent.parent
SHARED = PACKAGE / 'shaders'
PROFILES = {'ps20b': 'ps_2_b', 'vs20': 'vs_2_0'}
LIMITS = {
    'ps_2_b': {'instructions': 512, 'c': 32, 'i': 16, 'b': 16},
    'vs_2_0': {'instructions': 256, 'c': 256, 'i': 16, 'b': 16},
}
REGISTER_KINDS = {'c': 'float', 'i': 'integer', 'b': 'boolean'}
CONSTANT_REGISTER = re.compile(r'\b([cib])(\d+)\b')
LZMA_FILTER = {'id': lzma.FILTER_LZMA1, 'dict_size': 1 << 24, 'lc': 3, 'lp': 0, 'pb': 2}
LZMA_PROPERTIES = bytes([0x5D, 0x00, 0x00, 0x00, 0x01])
LINE_LENGTH = 100
COMMENT_LENGTH = 100
NAMESPACE = re.compile(r'[a-z][a-z0-9_]*')


def fail(message):
    print('build.py: ' + message, file=sys.stderr)
    sys.exit(2)


def find_compiler():
    if shutil.which('vkd3d-compiler'):
        return 'vkd3d-compiler'

    if shutil.which('nix'):
        result = subprocess.run(['nix', 'shell', 'nixpkgs#vkd3d', '-c', 'sh', '-c', 'command -v vkd3d-compiler'],
                                capture_output=True)
        path = result.stdout.decode().strip()

        if result.returncode == 0 and path:
            return path

    fail('vkd3d-compiler (vkd3d 1.12 or later) was not found on PATH and could not be run '
         'through `nix shell nixpkgs#vkd3d`')


def compile_shader(compiler, folder, path, profile):
    result = subprocess.run(
        [compiler, '-x', 'hlsl', '-p', profile, '-b', 'd3dbc', '-e', 'main', '--strip-debug', '-o', '-', path.name],
        cwd=folder, capture_output=True
    )

    if result.returncode != 0 or not result.stdout:
        fail('compiling %s failed:\n%s' % (path.name, result.stderr.decode(errors='replace')))

    bytecode = result.stdout

    if profile == 'ps_2_b':
        bytecode = b'\x01\x02\xff\xff' + bytecode[4:]

    return bytecode


def measure(compiler, bytecode, name):
    """Returns the instruction count of the bytecode and, by kind of constant register (c, i, b),
    the highest index it declares or reads plus 1."""
    result = subprocess.run([compiler, '-x', 'd3dbc', '-b', 'd3d-asm', '-'], input=bytecode, capture_output=True)

    if result.returncode != 0:
        fail('disassembling %s failed:\n%s' % (name, result.stderr.decode(errors='replace')))

    lines = result.stdout.decode().splitlines()[1:]
    instructions = sum(1 for line in lines if line.strip() and not re.match(r'\s*(dcl|def)', line))
    registers = dict.fromkeys(REGISTER_KINDS, 0)

    for line in lines:
        for kind, index in CONSTANT_REGISTER.findall(line):
            registers[kind] = max(registers[kind], int(index) + 1)

    return instructions, registers


def check_limits(name, profile, instructions, registers):
    limits = LIMITS[profile]

    if instructions > limits['instructions']:
        fail('%s has %d instructions, more than the %d of %s' % (name, instructions, limits['instructions'], profile))

    for kind, label in REGISTER_KINDS.items():
        if registers[kind] > limits[kind]:
            fail('%s uses the %s constant register %s%d, and %s has %s0 to %s%d: every literal takes a def '
                 'register of its own unless an earlier def holds its value in as many lanes; write the widest '
                 'use of a value first, or put literals into the spare lanes of a vector literal that is read whole'
                 % (name, label, kind, registers[kind] - 1, profile, kind, kind, limits[kind] - 1))


def vcs_file(bytecode, source):
    payload = struct.pack('<II', 0, len(bytecode)) + bytecode
    compressed = lzma.compress(payload, format=lzma.FORMAT_RAW, filters=[LZMA_FILTER])
    block = b'LZMA' + struct.pack('<II', len(payload), len(compressed)) + LZMA_PROPERTIES + compressed
    total = 48 + 4 + len(block) + 4
    header = struct.pack('<iiiIIII', 6, 1, 1, 0, 0, 2, zlib.crc32(source))
    records = struct.pack('<IIII', 0, 48, 0xFFFFFFFF, total) + struct.pack('<I', 0)

    return header + records + struct.pack('<I', 0x40000000 | len(block)) + block + struct.pack('<I', 0xFFFFFFFF)


def read_vcs(data):
    version, _total, _dynamic, _flags, _centroid, count, _crc = struct.unpack_from('<iiiIIII', data, 0)
    offset = struct.unpack_from('<I', data, 28 + 4)[0]
    size = struct.unpack_from('<I', data, offset)[0]

    if version != 6 or count != 2 or size >> 30 != 1:
        raise ValueError('unexpected header')

    block = data[offset + 4:offset + 4 + (size & 0x3FFFFFFF)]
    actual, packed = struct.unpack_from('<II', block, 4)
    decoder = lzma.LZMADecompressor(lzma.FORMAT_RAW, filters=[LZMA_FILTER])
    payload = decoder.decompress(block[17:17 + packed], actual)
    combo, length = struct.unpack_from('<II', payload, 0)

    if block[:4] != b'LZMA' or combo != 0 or 8 + length != actual:
        raise ValueError('unexpected block')

    if struct.unpack_from('<I', data, offset + 4 + len(block))[0] != 0xFFFFFFFF:
        raise ValueError('missing end marker')

    return payload[8:]


def schema_id(root):
    for game_file in sorted(root.glob('*.txt')):
        if (root / (game_file.stem + '.yml')).is_file():
            return game_file.stem

    return root.resolve().name


def package_global(root):
    match = re.search(r"s\.global\s*=\s*'(\w+)'", (root / 'packagespec.lua').read_text())

    return match.group(1) if match else None


def resolve_owner(arguments):
    """Returns the source folder, the output file, the namespace, the name of the owner for the
    doc block of the generated file (None for an owner given by options alone), the folder the
    source folder is named relative to in it, and the module the generated file belongs to (None
    outside of a package with a global)."""
    root = Path(arguments.owner) if arguments.owner else None
    output, namespace, title, module = None, None, None, None

    if root is None and not (arguments.shaders or arguments.output or arguments.namespace):
        root = PACKAGE

    if root is not None:
        if not root.is_dir():
            fail('%s is not a folder' % root)

        if (root / 'plugin').is_dir():
            output, namespace = root / 'plugin' / 'lib' / 'cl_shaders.lua', root.resolve().name
            title = 'the `%s` plugin' % namespace
        elif (root / 'schema').is_dir():
            output, namespace = root / 'schema' / 'lib' / 'cl_shaders.lua', schema_id(root)
            title = 'the `%s` schema' % namespace
        elif (root / 'packagespec.lua').is_file():
            output, namespace, module = root / 'lib' / 'cl_shaders.lua', root.resolve().name, package_global(root)
            title = ('the %s package' % module) if module else ('the `%s` package' % namespace)

    shaders = Path(arguments.shaders) if arguments.shaders else (root / 'shaders' if root is not None else None)
    output = Path(arguments.output) if arguments.output else output
    namespace = arguments.namespace or namespace

    if shaders is None or output is None or namespace is None:
        fail('%s is neither a plugin, a schema checkout nor a package; give --shaders, --output and --namespace'
             % (root if root is not None else 'no owner'))

    if not NAMESPACE.fullmatch(namespace):
        fail('the namespace %r is not made of lowercase letters, digits and underscores' % namespace)

    if not shaders.is_dir():
        fail('%s is not a folder' % shaders)

    base = root if root is not None else output.parent

    return shaders, output, namespace, title, base, module


def lua_file(namespace, title, origin, module, build_hash, files):
    entries = []

    for key, vcs in files:
        encoded = base64.b64encode(vcs).decode()
        lines = '\n'.join(encoded[i:i + LINE_LENGTH] for i in range(0, len(encoded), LINE_LENGTH))
        entries.append('    %s = [[\n%s\n]]' % (key, lines))

    owner = ('The compiled shaders of %s, registered' % title) if title else 'The compiled shaders registered'
    summary = (
        '%s under the namespace `%s`: one Valve compiled shader (.vcs) file per shader, as base64. '
        'Generated by the build script of the Shadow package from the folder `%s`; do not edit, '
        'rebuild instead. Shadow packs them into a GMA archive under names of its own and mounts it; '
        "`Shadow.create_material('%s/<name>')` makes a material of a pixel shader."
    ) % (owner, namespace, origin, namespace)
    doc = textwrap.wrap(summary, COMMENT_LENGTH - 3, break_on_hyphens=False)
    doc = ['--- ' + doc[0]] + ['-- ' + line for line in doc[1:]]

    if module:
        doc.append('-- @module [%s]' % module)

    return (
        '%s\n'
        '\n'
        "Shadow.register_shaders('%s', {\n"
        "  hash = '%s',\n"
        '  shaders = {\n'
        '%s\n'
        '  }\n'
        '})\n'
    ) % ('\n'.join(doc), namespace, build_hash, ',\n'.join(entries))


def compile_all(compiler, shaders):
    sources = sorted(shaders.glob('*.hlsl'))
    compiled = []

    if not sources:
        fail('%s holds no <name>_ps20b.hlsl or <name>_vs20.hlsl' % shaders)

    with tempfile.TemporaryDirectory(prefix='shadow-build-') as scratch:
        folder = Path(scratch)

        for header in SHARED.glob('*.h'):
            shutil.copyfile(header, folder / header.name)

        shutil.copytree(shaders, folder, dirs_exist_ok=True)

        for path in sources:
            match = re.fullmatch(r'(\w+)_(ps20b|vs20)\.hlsl', path.name)

            if not match:
                fail('%s is not named <name>_ps20b.hlsl or <name>_vs20.hlsl' % path.name)

            name, suffix = match.groups()
            profile = PROFILES[suffix]
            bytecode = compile_shader(compiler, folder, path, profile)
            instructions, registers = measure(compiler, bytecode, path.name)

            print('%-24s %4d instructions %3d constant registers %5d bytes'
                  % (path.name, instructions, registers['c'], len(bytecode)))
            check_limits(path.name, profile, instructions, registers)
            compiled.append((name, suffix, bytecode, path.read_bytes()))

    return compiled


def build(shaders, namespace, title, origin, module):
    compiled = compile_all(find_compiler(), shaders)
    digest = hashlib.sha256()

    for _, _, bytecode, _ in compiled:
        digest.update(bytecode)

    build_hash = digest.hexdigest()[:8]
    files = []

    for name, suffix, bytecode, source in compiled:
        vcs = vcs_file(bytecode, source)

        if read_vcs(vcs) != bytecode:
            fail('self-test: the .vcs file of %s_%s does not read back' % (name, suffix))

        files.append(('%s_%s' % (name, suffix), vcs))

    print('hash %s, %d bytes of .vcs files' % (build_hash, sum(len(vcs) for _, vcs in files)))

    return lua_file(namespace, title, origin, module, build_hash, files)


def main():
    parser = argparse.ArgumentParser(description='Compiles the shaders of a plugin, a schema or a package.')
    parser.add_argument('owner', nargs='?', help='plugin folder, schema checkout or package folder; Shadow without')
    parser.add_argument('--shaders', help='folder of the sources (default: <owner>/shaders)')
    parser.add_argument('--output', help='generated Lua file (default: from the layout of the owner)')
    parser.add_argument('--namespace', help='namespace of the shaders (default: the id of the owner)')
    parser.add_argument('--check', action='store_true', help='exit with 1 when the generated file is stale')
    arguments = parser.parse_args()

    shaders, output, namespace, title, base, module = resolve_owner(arguments)
    origin = Path(os.path.relpath(shaders.resolve(), base.resolve())).as_posix()
    content = build(shaders, namespace, title, origin, module)
    shown = os.path.relpath(output)

    if arguments.check:
        if not output.exists() or output.read_text() != content:
            print('%s does not match the shaders; rebuild it' % shown)
            sys.exit(1)

        print('%s is up to date' % shown)
        return

    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(content)
    print('wrote %s' % shown)


if __name__ == '__main__':
    main()
