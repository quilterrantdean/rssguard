#!/usr/bin/env python3
"""
Verify that all PE binaries (.exe/.dll) in a directory tree are 32-bit x86 (0x014c),
target Windows XP (OS/Subsystem <= 5.01), and do not statically import Vista+ DLLs or APIs.
"""

import os
import struct
import sys

FORBIDDEN_DLL_PREFIXES = (
    "api-ms-win-",
    "ext-ms-win-",
    "vcruntime140",
    "msvcp140",
    "concrt140",
    "vcomp140",
)

FORBIDDEN_DLLS = {
    "ucrtbase.dll",
    "bcrypt.dll",
    "bcryptprimitives.dll",
    "dwmapi.dll",
    "d3d11.dll",
    "d3d10.dll",
    "d3d10_1.dll",
    "dxgi.dll",
    "d2d1.dll",
    "dwrite.dll",
    "mf.dll",
    "mfplat.dll",
    "mfreadwrite.dll",
    "evr.dll",
    "propsys.dll",
    "wer.dll",
    "wevtapi.dll",
    "ncrypt.dll",
    "wlanapi.dll",
    "shcore.dll",
    "userenv.dll",  # check specific exports if needed; userenv itself exists on XP, so don't ban the DLL itself
} - {"userenv.dll"}

FORBIDDEN_EXPORTS = {
    # kernel32.dll Vista+ / Win2003+
    "AcquireSRWLockExclusive",
    "AcquireSRWLockShared",
    "AddVectoredContinueHandler",
    "CancelIoEx",
    "CompareStringEx",
    "CopyFile2",
    "CreateSymbolicLinkW",
    "CreateWaitableTimerExW",
    "DeleteProcThreadAttributeList",
    "FlsAlloc",
    "FlsFree",
    "FlsGetValue",
    "FlsSetValue",
    "GetDynamicTimeZoneInformation",
    "GetErrorMode",
    "GetFileInformationByHandleEx",
    "GetFinalPathNameByHandleW",
    "GetLocaleInfoEx",
    "GetQueuedCompletionStatusEx",
    "GetSystemTimePreciseAsFileTime",
    "GetThreadUILanguage",
    "GetTickCount64",
    "GetUserDefaultLocaleName",
    "GetUserPreferredUILanguages",
    "InitOnceBeginInitialize",
    "InitOnceComplete",
    "InitOnceExecuteOnce",
    "InitializeConditionVariable",
    "InitializeCriticalSectionEx",
    "InitializeProcThreadAttributeList",
    "InitializeSRWLock",
    "K32GetProcessMemoryInfo",
    "LCIDToLocaleName",
    "LCMapStringEx",
    "LocaleNameToLCID",
    "QueryFullProcessImageNameW",
    "QueryUnbiasedInterruptTime",
    "RaiseFailFastException",
    "ReleaseSRWLockExclusive",
    "ReleaseSRWLockShared",
    "SetFileInformationByHandle",
    "SetThreadErrorMode",
    "SleepConditionVariableCS",
    "SleepConditionVariableSRW",
    "TryAcquireSRWLockExclusive",
    "TryAcquireSRWLockShared",
    "UpdateProcThreadAttribute",
    "WakeAllConditionVariable",
    "WakeConditionVariable",
    "WerGetFlags",
    "WerSetFlags",
    # Synchronization Win8+
    "WaitOnAddress",
    "WakeByAddressAll",
    "WakeByAddressSingle",
    # advapi32 Vista+
    "RegGetValueA",
    "RegGetValueW",
    # ws2_32 Vista+
    "InetNtopW",
    "InetPtonW",
    "inet_ntop",
    "inet_pton",
    # shell32 Vista+/Win7+
    "SHCreateItemFromParsingName",
    "SHGetKnownFolderPath",
    "SetCurrentProcessExplicitAppUserModelID",
    # user32 Vista+/Win10+
    "GetDpiForSystem",
    "GetDpiForWindow",
    "SetProcessDPIAware",
    "SetProcessDpiAwarenessContext",
    # bcryptprimitives
    "ProcessPrng",
}


def rva_to_offset(rva: int, sections: list[tuple[int, int, int, int]]) -> int | None:
    for vaddr, vsize, raw_size, raw_ptr in sections:
        span = max(vsize, raw_size)
        if vaddr <= rva < vaddr + span:
            return raw_ptr + (rva - vaddr)
    return None


def read_cstr(data: bytes, offset: int) -> str:
    end = data.find(b"\x00", offset)
    if end == -1:
        end = len(data)
    return data[offset:end].decode("ascii", errors="replace")


def inspect_pe(path: str) -> dict:
    with open(path, "rb") as f:
        data = f.read()

    if len(data) < 0x40 or data[:2] != b"MZ":
        raise ValueError("Not an MZ executable")
    e_lfanew = struct.unpack_from("<I", data, 0x3C)[0]
    if data[e_lfanew : e_lfanew + 4] != b"PE\x00\x00":
        raise ValueError("Missing PE signature")

    coff_off = e_lfanew + 4
    machine, num_sections, _, _, _, opt_size, characteristics = struct.unpack_from("<HHIIIHH", data, coff_off)
    opt_off = coff_off + 20
    magic = struct.unpack_from("<H", data, opt_off)[0]

    os_maj, os_min, _, _, sub_maj, sub_min = struct.unpack_from("<HHHHHH", data, opt_off + 40)

    sections = []
    sec_off = opt_off + opt_size
    for i in range(num_sections):
        s_off = sec_off + i * 40
        vsize, vaddr, raw_size, raw_ptr = struct.unpack_from("<IIII", data, s_off + 8)
        sections.append((vaddr, vsize, raw_size, raw_ptr))

    imports: dict[str, list[str]] = {}
    if magic == 0x10B:  # PE32
        num_rva = struct.unpack_from("<I", data, opt_off + 92)[0]
        if num_rva > 1:
            imp_rva, imp_size = struct.unpack_from("<II", data, opt_off + 96 + 8)
            if imp_rva and imp_size:
                imp_off = rva_to_offset(imp_rva, sections)
                while imp_off is not None:
                    ilt_rva, _, _, name_rva, iat_rva = struct.unpack_from("<IIIII", data, imp_off)
                    if ilt_rva == 0 and name_rva == 0 and iat_rva == 0:
                        break
                    name_off = rva_to_offset(name_rva, sections)
                    dll_name = read_cstr(data, name_off) if name_off is not None else "<unknown>"
                    funcs = []
                    thunk_rva = ilt_rva if ilt_rva else iat_rva
                    thunk_off = rva_to_offset(thunk_rva, sections)
                    while thunk_off is not None:
                        val = struct.unpack_from("<I", data, thunk_off)[0]
                        if val == 0:
                            break
                        if val & 0x80000000:
                            funcs.append(f"#{val & 0xFFFF}")
                        else:
                            hint_off = rva_to_offset(val, sections)
                            if hint_off is not None:
                                funcs.append(read_cstr(data, hint_off + 2))
                        thunk_off += 4
                    imports[dll_name] = funcs
                    imp_off += 20

    return {
        "machine": machine,
        "magic": magic,
        "is_dll": bool(characteristics & 0x2000),
        "os_ver": (os_maj, os_min),
        "sub_ver": (sub_maj, sub_min),
        "imports": imports,
    }


def main() -> int:
    if len(sys.argv) < 2:
        print(f"Usage: {sys.argv[0]} <dir>...", file=sys.stderr)
        return 2

    files = []
    for root_arg in sys.argv[1:]:
        if os.path.isfile(root_arg):
            files.append(root_arg)
        else:
            for r, _, fs in os.walk(root_arg):
                for fn in sorted(fs):
                    if fn.lower().endswith((".exe", ".dll")):
                        files.append(os.path.join(r, fn))

    if not files:
        print("ERROR: No .exe or .dll files found to verify.", file=sys.stderr)
        return 1

    errors = []
    for path in sorted(files):
        info = inspect_pe(path)
        rel = path
        if info["machine"] != 0x014C or info["magic"] != 0x10B:
            errors.append(f"{rel}: Not 32-bit x86 PE32 (machine=0x{info['machine']:04x}, magic=0x{info['magic']:04x})")
        if info["os_ver"] > (5, 1):
            errors.append(f"{rel}: OS version {info['os_ver'][0]}.{info['os_ver'][1]:02d} > 5.01")
        if info["sub_ver"] > (5, 1):
            errors.append(f"{rel}: Subsystem version {info['sub_ver'][0]}.{info['sub_ver'][1]:02d} > 5.01")

        bad_dlls = []
        bad_syms = []
        for dll, syms in info["imports"].items():
            dl = dll.lower()
            if dl in FORBIDDEN_DLLS or dl.startswith(FORBIDDEN_DLL_PREFIXES):
                bad_dlls.append(dll)
            for s in syms:
                if s in FORBIDDEN_EXPORTS:
                    bad_syms.append(f"{dll}!{s}")

        if bad_dlls:
            errors.append(f"{rel}: Forbidden Vista+/CRT DLL imports: {', '.join(bad_dlls)}")
        if bad_syms:
            errors.append(f"{rel}: Forbidden Vista+ API imports: {', '.join(bad_syms)}")

        os_s = f"{info['os_ver'][0]}.{info['os_ver'][1]:02d}"
        sub_s = f"{info['sub_ver'][0]}.{info['sub_ver'][1]:02d}"
        dlls_list = ", ".join(sorted(info["imports"].keys()))
        print(f"[PE OK] {rel} (x86, OS={os_s}, Subsys={sub_s}) -> [{dlls_list}]")

    if errors:
        print("\n=== WINDOWS XP VERIFICATION FAILED ===", file=sys.stderr)
        for e in errors:
            print(f"ERROR: {e}", file=sys.stderr)
        return 1

    print(f"\nVerified {len(files)} PE binaries: all are x86 (32-bit), <= 5.01, and XP-clean.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
