"""Turns an app's program into a library that LiveContainer can open: the same change LCPatchExecSlice (LCMachOUtils.m)
makes to every app inside, made here because the updater is delivered ready.
    python3 as_library.py <program> <name>
"""
import struct, sys

LC_SEGMENT_64, LC_LOAD_DYLINKER, LC_ID_DYLIB, LC_CODE_SIGNATURE = 0x19, 0xE, 0xD, 0x1D
MH_EXECUTE, MH_DYLIB, MH_PIE, MH_NO_REEXPORTED_DYLIBS = 2, 6, 0x200000, 0x100000
HEADER = 32


def convert(data, name):
    data = bytearray(data)
    magic, _, _, kind, count, size, flags, _ = struct.unpack_from("<8I", data)
    if magic != 0xFEEDFACF: raise ValueError("not a 64 bit program for one processor")
    if kind != MH_EXECUTE: raise ValueError(f"not a program (type {kind})")
    at, room, zero, commands = HEADER, None, None, []
    for _ in range(count):
        command, length = struct.unpack_from("<2I", data, at)
        commands.append(command)
        if command == LC_SEGMENT_64:
            segment = bytes(data[at + 8:at + 24]).rstrip(b"\0")
            sections = struct.unpack_from("<I", data, at + 64)[0]
            if segment == b"__PAGEZERO": zero = at
            for i in range(sections):
                section = at + 72 + 80 * i
                offset = struct.unpack_from("<I", data, section + 48)[0]
                if offset: room = min(room or offset, offset)
        at += length
    if at != HEADER + size or zero is None or room is None: raise ValueError("its header isn't as expected")
    if LC_ID_DYLIB in commands: raise ValueError("it is a library already")
    # one page of nothing instead of 4 GB, just below the program; the number of segments stays, so its fixups stay right
    struct.pack_into("<2Q", data, zero + 24, 0x100000000 - 0x4000, 0x4000)
    text = name.encode() + b"\0"
    text += b"\0" * (-len(text) % 8)
    entry = struct.pack("<6I", LC_ID_DYLIB, 24 + len(text), 24, 2, 0x10000, 0x10000) + text
    signature = 0 if LC_CODE_SIGNATURE in commands else 16
    if at + len(entry) + signature > room: raise ValueError(f"no room in its header ({room - at} bytes)")
    if any(data[at:at + len(entry)]): raise ValueError("what follows its header isn't empty")
    data[HEADER:at + len(entry)] = entry + data[HEADER:at]
    flags = (flags | MH_NO_REEXPORTED_DYLIBS) & ~MH_PIE
    struct.pack_into("<4I", data, 12, MH_DYLIB, count + 1, size + len(entry), flags)
    return bytes(data)


if __name__ == "__main__":
    path, name = sys.argv[1:]
    with open(path, "rb") as file: before = file.read()
    after = convert(before, name)
    with open(path, "wb") as file: file.write(after)
    print(f"{name}: a library now, {len(after)} bytes")
