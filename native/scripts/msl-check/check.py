"""Syntax- and type-check the runtime-compiled Metal shaders without a Mac.

The renderer compiles its MSL source (a Swift raw string) when it starts, so a typo only
shows up when the app runs on Apple hardware. This rewrites the source into C++ against a
stand-in for metal_stdlib (metal_stub.h: clang ext vectors, matrices, textures, declarations
only) and runs clang -fsyntax-only. It catches undeclared names, wrong argument counts and
types, vector size mismatches and bad swizzles; it does not catch Metal-only rules (address
spaces, binding attributes, reserved words such as `vertex` used as a name).

    python3 native/scripts/msl-check/check.py native/Sources/QuietMoonRender/Shaders.swift

Sources with @PLACEHOLDER@ substitutions (OrbitShaders.swift) need them filled in first.
"""
import os
import re
import subprocess
import sys
import tempfile

here = os.path.dirname(os.path.abspath(__file__))
source = open(sys.argv[1]).read()
match = re.search(r'#"""\n(.*?)\n"""#', source, re.S)
if not match:
    sys.exit('no #"""..."""# shader string found')
code = match.group(1)


def interpolated(m):
    # \#(name): another shader string spliced in, defined in a sibling Swift file
    folder = os.path.dirname(os.path.abspath(sys.argv[1]))
    for file in sorted(os.listdir(folder)):
        if file.endswith('.swift'):
            found = re.search(r'let ' + m.group(1) + r'\s*=\s*#"""\n(.*?)\n"""#', open(os.path.join(folder, file)).read(), re.S)
            if found:
                return found.group(1)
    sys.exit(f'no shader string named {m.group(1)} next to {sys.argv[1]}')


code = re.sub(r'\\#\((\w+)\)', interpolated, code)
code = code.replace('#include <metal_stdlib>', '#include "metal_stub.h"')
# Vector constructors become variadic helpers; float literals get an f so they stay float
code = re.sub(r'\b(float|int|uint|half)([234])\(', r'make_\1\2(', code)
code = re.sub(r'\bpacked_float3\(', 'make_float3(', code)
# Function constants are set when a pipeline is built: stand in with a value
code = re.sub(r'(constant\s+bool\s+\w+)\s*\[\[function_constant\(\d+\)\]\];', r'\1 = false;', code)
number = r'(?<![\w.])(\d+\.\d*(?:[eE][-+]?\d+)?|\.\d+(?:[eE][-+]?\d+)?|\d+[eE][-+]?\d+)(?![\w.])'
code = re.sub(number, r'\1f', code)
with tempfile.NamedTemporaryFile('w', suffix='.cpp', delete=False) as f:
    f.write(code)
result = subprocess.run(['clang++', '-std=c++17', '-fsyntax-only', '-Wno-unknown-attributes',
                         '-Wno-ignored-attributes', '-Wno-c++11-narrowing', '-ferror-limit=60',
                         '-I', here, f.name], capture_output=True, text=True)
os.unlink(f.name)
if result.returncode != 0:
    print(result.stderr)
    sys.exit(1)
print('OK: no syntax or type errors')
