#!/usr/bin/env python3
"""Compiles the shaders of an owner (a plugin, a project, a package or Shadow itself) and writes
the Lua file that delivers them to the clients.

    build.py                      Shadow: shaders/ to lib/cl_shaders.lua, namespace shadow
    build.py plugins/specter      a plugin: shaders/ to plugin/lib/cl_shaders.lua, namespace
                                  the plugin id (the name of the folder)
    build.py ~/code/hl2rp         a project checkout: shaders/ to project/lib/cl_shaders.lua,
                                  namespace the project id (the <id>.txt next to <id>.yml)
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

Direct3D 9 holds a shader of these profiles to three more rules that vkd3d does not know. The
runtime checks them when it creates the shader, and a pixel shader it refuses draws opaque white
(a textured one its first texture, unchanged) with no error anywhere, while the GL translation of
the Linux and macOS clients accepts such a shader. The script therefore rewrites what vkd3d
compiled, without changing what a shader computes:

- An instruction reads one float constant register only, as often as it likes, and likewise one
  input register (v#) and, in a pixel shader, one texture coordinate register (t#):
  `mad r0, r1, c0, c1` is refused, `mad r0, r1, c0.x, c0.y` is not. A register that an instruction
  reads next to another of its kind is copied into a temporary register by a `mov` at the start of
  the shader, and such instructions read the copy; as few registers as possible are copied.
- A texture read takes its coordinates from a register as it is, without a swizzle or a modifier:
  `texld r0, r1.zwzz, s0` is refused. Where the lanes the sampler reads are in place already
  (`t0.xyxx` with a 2D sampler) the swizzle is dropped, otherwise a `mov` in front of the read
  puts the coordinates into a temporary register.
- A pixel shader writes its outputs (oC#, oDepth) with `mov` alone: `abs oC0, r0` is refused. Any
  other instruction writes a temporary register instead, and a `mov` behind it puts that into
  the output.

The copies count among the instructions the script prints, and a shader that runs out of temporary
registers (32 in ps_2_b, 12 in vs_2_0) fails the build.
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
TEMPORARIES = {'ps_2_b': 32, 'vs_2_0': 12}
REGISTER_KINDS = {'c': 'float', 'i': 'integer', 'b': 'boolean'}
CONSTANT_REGISTER = re.compile(r'\b([cib])(\d+)\b')
LZMA_FILTER = {'id': lzma.FILTER_LZMA1, 'dict_size': 1 << 24, 'lc': 3, 'lp': 0, 'pb': 2}
LZMA_PROPERTIES = bytes([0x5D, 0x00, 0x00, 0x00, 0x01])
LINE_LENGTH = 100
COMMENT_LENGTH = 100
NAMESPACE = re.compile(r'[a-z][a-z0-9_]*')

# Direct3D 9 bytecode: a version token, then instructions of one opcode token and its parameter
# tokens, comments in between and an end token. The opcode token holds the opcode in bits 0 to 15,
# flags of the opcode in bits 16 to 23 and the count of parameter tokens in bits 24 to 27; a
# comment token holds the count of its words in bits 16 to 30. A parameter token names a register
# by its number (bits 0 to 10) and its kind (bits 28 to 30, and 11 and 12 above them). A
# destination parameter holds the write mask in bits 16 to 19; a source parameter the relative
# addressing flag (bit 13), the swizzle (bits 16 to 23, two per lane) and the modifier (bits 24 to
# 27). The second token of a `dcl` is a destination parameter; the first one holds the kind of a
# declared sampler in bits 27 to 30.
OPCODE_MOV, OPCODE_DCL, OPCODE_TEXLD, OPCODE_DEF, OPCODE_DEFB, OPCODE_DEFI = 1, 31, 66, 81, 47, 48
OPCODE_COMMENT, OPCODE_END = 0xFFFE, 0xFFFF
DECLARATIONS = {OPCODE_DCL, OPCODE_DEF, OPCODE_DEFB, OPCODE_DEFI}
# call, callnz, loop, label, rep, if, ifc, breakc and texkill: every parameter is read.
OPCODES_WITHOUT_DESTINATION = {25, 26, 27, 30, 38, 40, 41, 45, 65}
REGISTER_TEMPORARY, REGISTER_INPUT, REGISTER_CONSTANT, REGISTER_TEXTURE, REGISTER_SAMPLER = 0, 1, 2, 3, 10
# The color and depth outputs of a pixel shader.
PIXEL_OUTPUT_KINDS = {8, 9}
# The kinds of register of which an instruction may read one only; in a vertex shader the number
# of the texture coordinate registers belongs to the address register.
SINGLE_READ_KINDS = {
    'ps_2_b': {REGISTER_CONSTANT, REGISTER_INPUT, REGISTER_TEXTURE},
    'vs_2_0': {REGISTER_CONSTANT, REGISTER_INPUT},
}
SAMPLER_2D = 2
RELATIVE_ADDRESSING = 1 << 13
MOV_INSTRUCTION = OPCODE_MOV | 2 << 24
PARAMETER, ALL_LANES, IDENTITY_SWIZZLE = 0x80000000, 0xF, 0xE4
PARAMETER_REGISTER_BITS = 0x70001FFF
SOURCE_SWIZZLE_AND_MODIFIER_BITS = 0x0FFF0000
DESTINATION_MODIFIER_BITS = 0x00F00000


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


def register_of(token):
    """Returns the kind and the number of the register a parameter token names."""
    return (token >> 28 & 7) | (token >> 8 & 0x18), token & 0x7FF


def register_bits(kind, number):
    """Returns the bits of a parameter token that name a register."""
    return (kind & 7) << 28 | (kind & 0x18) << 8 | number


def instructions_of(words):
    """Yields the index of the opcode token, the opcode and the count of parameter tokens of every
    instruction of the bytecode, comments left out."""
    index = 1

    while index < len(words):
        opcode = words[index] & 0xFFFF

        if opcode == OPCODE_END:
            return

        if opcode == OPCODE_COMMENT:
            index += 1 + (words[index] >> 16 & 0x7FFF)
            continue

        count = words[index] >> 24 & 0xF

        yield index, opcode, count
        index += 1 + count


def sources_of(index, opcode, count):
    """Returns the indices of the source parameter tokens of an instruction."""
    return range(index + 1 if opcode in OPCODES_WITHOUT_DESTINATION else index + 2, index + 1 + count)


def layout_of(words):
    """Returns the index of the first instruction that is no declaration, the count of temporary
    registers in use (the highest number plus 1), the write mask every register was declared with
    and the kind of every declared sampler."""
    body, temporaries, masks, samplers = None, 0, {}, {}

    for index, opcode, count in instructions_of(words):
        if opcode == OPCODE_DCL:
            register = register_of(words[index + 2])
            masks[register] = words[index + 2] >> 16 & ALL_LANES

            if register[0] == REGISTER_SAMPLER:
                samplers[register[1]] = words[index + 1] >> 27 & 0xF

        if opcode in DECLARATIONS:
            continue

        if body is None:
            body = index

        for token in words[index + 1:index + 1 + count]:
            kind, number = register_of(token)

            if kind == REGISTER_TEMPORARY:
                temporaries = max(temporaries, number + 1)

    return body, temporaries, masks, samplers


def shared_reads(words, profile):
    """Returns, for every instruction that reads more than one register of a kind of which
    Direct3D 9 lets it read one, the indices of its source parameter tokens and the set of those
    registers, each as its kind and its number."""
    kinds = SINGLE_READ_KINDS[profile]
    found = []

    for index, opcode, count in instructions_of(words):
        if opcode in DECLARATIONS:
            continue

        sources = sources_of(index, opcode, count)
        read = {register_of(words[i]) for i in sources}

        for kind in kinds:
            registers = {register for register in read if register[0] == kind}

            if len(registers) > 1:
                found.append((sources, registers))

    return found


def copy_shared_registers(words, profile, name, temporaries, masks):
    """Leaves no instruction that reads more than one constant register, more than one input
    register or, in a pixel shader, more than one texture coordinate register. A register is
    copied into a temporary one by a `mov` in front of the first instruction, in the lanes it was
    declared with, and the instructions that read it next to another register of its kind read
    the copy, with the swizzle and the modifier they read the register with. The registers to
    copy are chosen one at a time: the one that the most instructions still read next to another
    of its kind, the lowest of those. Returns the count of temporary registers in use afterward."""
    reads = shared_reads(words, profile)
    copied = []

    while True:
        counts = {}

        for _, registers in reads:
            left = registers.difference(copied)

            if len(left) > 1:
                for register in left:
                    counts[register] = counts.get(register, 0) + 1

        if not counts:
            break

        copied.append(min(counts, key=lambda register: (-counts[register], register)))

    if not copied:
        return temporaries

    copies = {register: temporaries + position for position, register in enumerate(copied)}
    moves = []

    for sources, _ in reads:
        for i in sources:
            if words[i] & RELATIVE_ADDRESSING:
                fail('%s reads two registers of a kind in an instruction that uses the address register, which '
                     'the rewrite to one register per instruction does not cover' % name)

            register = register_of(words[i])

            if register in copies:
                words[i] = words[i] & ~PARAMETER_REGISTER_BITS | copies[register]

    for register in copied:
        mask = masks.get(register, ALL_LANES)
        lanes = [lane for lane in range(4) if mask >> lane & 1]
        swizzle = sum((lane if lane in lanes else lanes[0]) << 2 * lane for lane in range(4))

        moves += [MOV_INSTRUCTION, PARAMETER | mask << 16 | copies[register],
                  PARAMETER | swizzle << 16 | register_bits(*register)]

    body = layout_of(words)[0]
    words[body:body] = moves

    return temporaries + len(copied)


def unswizzle_texture_reads(words, temporaries, samplers):
    """Leaves no texture read whose coordinate register has a swizzle or a modifier. Where the
    lanes the read uses are in place and there is no modifier the swizzle is dropped: two lanes
    for a 2D sampler, three for a cube or volume sampler, all four for a projected or biased
    read. Otherwise a `mov` in front of the read puts the coordinates into one temporary register,
    which all such reads of the shader share. Returns the count of temporary registers in use
    afterward."""
    moved = []

    for index, opcode, count in instructions_of(words):
        if opcode != OPCODE_TEXLD:
            continue

        coordinates = words[index + 2]
        swizzle, modifier = coordinates >> 16 & 0xFF, coordinates >> 24 & 0xF

        if swizzle == IDENTITY_SWIZZLE and not modifier:
            continue

        if words[index] >> 16 & 0xFF:
            used = 4
        else:
            used = 2 if samplers.get(register_of(words[index + 3])[1]) == SAMPLER_2D else 3

        if not modifier and all(swizzle >> 2 * lane & 3 == lane for lane in range(used)):
            words[index + 2] = coordinates & ~SOURCE_SWIZZLE_AND_MODIFIER_BITS | IDENTITY_SWIZZLE << 16
        else:
            moved.append(index)

    for index in reversed(moved):
        coordinates = words[index + 2]

        words[index + 2] = PARAMETER | IDENTITY_SWIZZLE << 16 | temporaries
        words[index:index] = [MOV_INSTRUCTION, PARAMETER | ALL_LANES << 16 | temporaries, coordinates]

    return temporaries + 1 if moved else temporaries


def computed_outputs(words):
    """Returns the indices of the instructions of a pixel shader, other than `mov`, that write an
    output register."""
    return [index for index, opcode, count in instructions_of(words)
            if opcode not in DECLARATIONS and opcode not in OPCODES_WITHOUT_DESTINATION and opcode != OPCODE_MOV
            and count > 0 and register_of(words[index + 1])[0] in PIXEL_OUTPUT_KINDS]


def move_outputs(words, temporaries):
    """Leaves no instruction of a pixel shader other than `mov` that writes an output register:
    such an instruction writes one temporary register, which all of them share, in the lanes
    and with the modifier it wrote the output with, and a `mov` behind it puts those lanes into
    the output. Returns the count of temporary registers in use afterward."""
    computed = computed_outputs(words)

    for index in reversed(computed):
        output = words[index + 1]
        behind = index + 1 + (words[index] >> 24 & 0xF)

        words[index + 1] = output & ~PARAMETER_REGISTER_BITS | temporaries
        words[behind:behind] = [MOV_INSTRUCTION, output & ~DESTINATION_MODIFIER_BITS,
                                PARAMETER | IDENTITY_SWIZZLE << 16 | temporaries]

    return temporaries + 1 if computed else temporaries


def texture_reads_with_swizzle(words):
    """Returns the count of texture reads whose coordinate register has a swizzle or a modifier."""
    return sum(1 for index, opcode, _ in instructions_of(words)
               if opcode == OPCODE_TEXLD and words[index + 2] >> 16 & 0xFFF != IDENTITY_SWIZZLE)


def fit_direct3d(bytecode, profile, name):
    """Returns the bytecode rewritten to the rules of Direct3D 9 that vkd3d does not follow (see
    the top of this file): one register of a kind per instruction, texture reads from coordinate
    registers without a swizzle, and pixel shader outputs written with `mov`. Bytecode that
    follows them comes back as it is."""
    words = list(struct.unpack('<%dI' % (len(bytecode) // 4), bytecode))
    _, temporaries, masks, samplers = layout_of(words)

    temporaries = copy_shared_registers(words, profile, name, temporaries, masks)
    temporaries = unswizzle_texture_reads(words, temporaries, samplers)

    if profile == 'ps_2_b':
        temporaries = move_outputs(words, temporaries)

    if temporaries > TEMPORARIES[profile]:
        fail('%s needs %d temporary registers once it follows the rules of Direct3D 9, and %s has %d: let fewer '
             'different constants meet in one instruction (pack literals into one vector literal)'
             % (name, temporaries, profile, TEMPORARIES[profile]))

    if shared_reads(words, profile) or texture_reads_with_swizzle(words) or (
            profile == 'ps_2_b' and computed_outputs(words)):
        fail('%s still breaks a rule of Direct3D 9 after the rewrite' % name)

    return struct.pack('<%dI' % len(words), *words)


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


def project_id(root):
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
        elif (root / 'project').is_dir():
            output, namespace = root / 'project' / 'lib' / 'cl_shaders.lua', project_id(root)
            title = 'the `%s` project' % namespace
        elif (root / 'packagespec.lua').is_file():
            output, namespace, module = root / 'lib' / 'cl_shaders.lua', root.resolve().name, package_global(root)
            title = ('the %s package' % module) if module else ('the `%s` package' % namespace)

    shaders = Path(arguments.shaders) if arguments.shaders else (root / 'shaders' if root is not None else None)
    output = Path(arguments.output) if arguments.output else output
    namespace = arguments.namespace or namespace

    if shaders is None or output is None or namespace is None:
        fail('%s is neither a plugin, a project checkout nor a package; give --shaders, --output and --namespace'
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
            bytecode = fit_direct3d(bytecode, profile, path.name)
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
    parser = argparse.ArgumentParser(description='Compiles the shaders of a plugin, a project or a package.')
    parser.add_argument('owner', nargs='?', help='plugin folder, project checkout or package folder; Shadow without')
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
