#!/usr/bin/env python3
"""
Patch a temporary copy of Go (>= 1.26 / 1.27) GOROOT for Windows XP x86 (5.01, GO386=sse2).
Eliminates Vista+/Win7+/Win8+ hard DLL/symbol dependencies while preserving behavior on newer Windows.
"""

import os
import sys


def replace_once(path: str, old: str, new: str) -> None:
    with open(path, "r", encoding="utf-8") as f:
        data = f.read()
    count = data.count(old)
    if count != 1:
        raise RuntimeError(f"Expected 1 occurrence in {path}, found {count} for:\n{old[:200]}")
    data = data.replace(old, new, 1)
    with open(path, "w", encoding="utf-8") as f:
        f.write(data)


def patch_pe(goroot: str) -> None:
    pe_go = os.path.join(goroot, "src", "cmd", "link", "internal", "ld", "pe.go")
    replace_once(
        pe_go,
        "\tPeMinimumTargetMajorVersion = 10\n\tPeMinimumTargetMinorVersion = 0",
        "\tPeMinimumTargetMajorVersion = 5\n\tPeMinimumTargetMinorVersion = 1",
    )


def patch_os_windows(goroot: str) -> None:
    os_go = os.path.join(goroot, "src", "runtime", "os_windows.go")

    for old_import in [
        '//go:cgo_import_dynamic runtime._AddVectoredContinueHandler AddVectoredContinueHandler%2 "kernel32.dll"\n',
        '//go:cgo_import_dynamic runtime._CreateWaitableTimerExW CreateWaitableTimerExW%4 "kernel32.dll"\n',
        '//go:cgo_import_dynamic runtime._GetErrorMode GetErrorMode%0 "kernel32.dll"\n',
        '//go:cgo_import_dynamic runtime._RaiseFailFastException RaiseFailFastException%3 "kernel32.dll"\n',
        '//go:cgo_import_dynamic runtime._WerGetFlags WerGetFlags%2 "kernel32.dll"\n',
        '//go:cgo_import_dynamic runtime._WerSetFlags WerSetFlags%1 "kernel32.dll"\n',
    ]:
        replace_once(os_go, old_import, "")

    replace_once(
        os_go,
        '//go:cgo_import_dynamic runtime._GetQueuedCompletionStatusEx GetQueuedCompletionStatusEx%6 "kernel32.dll"\n',
        '//go:cgo_import_dynamic runtime._GetQueuedCompletionStatus GetQueuedCompletionStatus%5 "kernel32.dll"\n',
    )

    for old_var in [
        "\t_AddVectoredContinueHandler,\n",
        "\t_CreateWaitableTimerExW,\n",
        "\t_GetErrorMode,\n",
        "\t_GetQueuedCompletionStatusEx,\n",
        "\t_RaiseFailFastException,\n",
        "\t_WerGetFlags,\n",
        "\t_WerSetFlags,\n",
    ]:
        replace_once(os_go, old_var, "")

    replace_once(
        os_go,
        "\t_GetProcessAffinityMask,\n",
        "\t_GetProcessAffinityMask,\n\t_GetQueuedCompletionStatus,\n",
    )

    replace_once(
        os_go,
        "\t// Use ProcessPrng to generate cryptographically random data.\n\t_ProcessPrng stdFunction\n",
        "\t// Use ProcessPrng (or XP SystemFunction036 fallback) to generate cryptographically random data.\n"
        "\t_ProcessPrng stdFunction\n\n"
        "\t// Optional Vista+/Win7+ kernel32.dll functions resolved dynamically for Windows XP compatibility.\n"
        "\t_AddVectoredContinueHandler  stdFunction\n"
        "\t_CreateWaitableTimerExW      stdFunction\n"
        "\t_GetErrorMode                stdFunction\n"
        "\t_GetQueuedCompletionStatusEx stdFunction\n"
        "\t_RaiseFailFastException      stdFunction\n"
        "\t_WerGetFlags                 stdFunction\n"
        "\t_WerSetFlags                 stdFunction\n",
    )

    replace_once(
        os_go,
        "\tbcryptprimitivesdll = [...]uint16{'b', 'c', 'r', 'y', 'p', 't', 'p', 'r', 'i', 'm', 'i', 't', 'i', 'v', 'e', 's', '.', 'd', 'l', 'l', 0}\n",
        "\tadvapi32dll         = [...]uint16{'a', 'd', 'v', 'a', 'p', 'i', '3', '2', '.', 'd', 'l', 'l', 0}\n"
        "\tbcryptprimitivesdll = [...]uint16{'b', 'c', 'r', 'y', 'p', 't', 'p', 'r', 'i', 'm', 'i', 't', 'i', 'v', 'e', 's', '.', 'd', 'l', 'l', 0}\n"
        "\tkernel32dll         = [...]uint16{'k', 'e', 'r', 'n', 'e', 'l', '3', '2', '.', 'd', 'l', 'l', 0}\n",
    )

    replace_once(
        os_go,
        "func windowsLoadSystemLib(name []uint16) uintptr {\n"
        "\tconst _LOAD_LIBRARY_SEARCH_SYSTEM32 = 0x00000800\n"
        "\treturn stdcall(_LoadLibraryExW, uintptr(unsafe.Pointer(&name[0])), 0, _LOAD_LIBRARY_SEARCH_SYSTEM32)\n"
        "}",
        "func windowsLoadSystemLib(name []uint16) uintptr {\n"
        "\tconst _LOAD_LIBRARY_SEARCH_SYSTEM32 = 0x00000800\n"
        "\th := stdcall(_LoadLibraryExW, uintptr(unsafe.Pointer(&name[0])), 0, _LOAD_LIBRARY_SEARCH_SYSTEM32)\n"
        "\tif h == 0 {\n"
        "\t\th = stdcall(_LoadLibraryExW, uintptr(unsafe.Pointer(&name[0])), 0, 0)\n"
        "\t}\n"
        "\treturn h\n"
        "}",
    )

    replace_once(
        os_go,
        "\tbcryptPrimitives := windowsLoadSystemLib(bcryptprimitivesdll[:])\n"
        "\tif bcryptPrimitives == 0 {\n"
        "\t\tthrow(\"bcryptprimitives.dll not found\")\n"
        "\t}\n"
        "\t_ProcessPrng = windowsFindfunc(bcryptPrimitives, []byte(\"ProcessPrng\\000\"))",
        "\tbcryptPrimitives := windowsLoadSystemLib(bcryptprimitivesdll[:])\n"
        "\tif bcryptPrimitives != 0 {\n"
        "\t\t_ProcessPrng = windowsFindfunc(bcryptPrimitives, []byte(\"ProcessPrng\\000\"))\n"
        "\t}\n"
        "\tif _ProcessPrng == nil {\n"
        "\t\tadvapi32 := windowsLoadSystemLib(advapi32dll[:])\n"
        "\t\tif advapi32 == 0 {\n"
        "\t\t\tthrow(\"advapi32.dll not found\")\n"
        "\t\t}\n"
        "\t\t_ProcessPrng = windowsFindfunc(advapi32, []byte(\"SystemFunction036\\000\"))\n"
        "\t\tif _ProcessPrng == nil {\n"
        "\t\t\tthrow(\"SystemFunction036 not found\")\n"
        "\t\t}\n"
        "\t}\n\n"
        "\tk32 := windowsLoadSystemLib(kernel32dll[:])\n"
        "\tif k32 != 0 {\n"
        "\t\t_AddVectoredContinueHandler = windowsFindfunc(k32, []byte(\"AddVectoredContinueHandler\\000\"))\n"
        "\t\t_CreateWaitableTimerExW = windowsFindfunc(k32, []byte(\"CreateWaitableTimerExW\\000\"))\n"
        "\t\t_GetErrorMode = windowsFindfunc(k32, []byte(\"GetErrorMode\\000\"))\n"
        "\t\t_GetQueuedCompletionStatusEx = windowsFindfunc(k32, []byte(\"GetQueuedCompletionStatusEx\\000\"))\n"
        "\t\t_RaiseFailFastException = windowsFindfunc(k32, []byte(\"RaiseFailFastException\\000\"))\n"
        "\t\t_WerGetFlags = windowsFindfunc(k32, []byte(\"WerGetFlags\\000\"))\n"
        "\t\t_WerSetFlags = windowsFindfunc(k32, []byte(\"WerSetFlags\\000\"))\n"
        "\t}",
    )

    replace_once(
        os_go,
        "func createHighResTimer() uintptr {\n"
        "\t// As per @jstarks, see\n"
        "\t// https://github.com/golang/go/issues/8687#issuecomment-656259353\n"
        "\treturn stdcall(_CreateWaitableTimerExW, 0, 0,",
        "func createHighResTimer() uintptr {\n"
        "\tif _CreateWaitableTimerExW == nil {\n"
        "\t\treturn 0\n"
        "\t}\n"
        "\t// As per @jstarks, see\n"
        "\t// https://github.com/golang/go/issues/8687#issuecomment-656259353\n"
        "\treturn stdcall(_CreateWaitableTimerExW, 0, 0,",
    )


def patch_signal_windows(goroot: str) -> None:
    sig_go = os.path.join(goroot, "src", "runtime", "signal_windows.go")

    replace_once(
        sig_go,
        "func preventErrorDialogs() {\n"
        "\terrormode := stdcall(_GetErrorMode)\n"
        "\tstdcall(_SetErrorMode, errormode|windows.SEM_FAILCRITICALERRORS|windows.SEM_NOGPFAULTERRORBOX|windows.SEM_NOOPENFILEERRORBOX)\n\n"
        "\t// Disable WER fault reporting UI.\n"
        "\t// Do this even if WER is disabled as a whole,\n"
        "\t// as WER might be enabled later with setTraceback(\"wer\")\n"
        "\t// and we still want the fault reporting UI to be disabled if this happens.\n"
        "\tvar werflags uintptr\n"
        "\tstdcall(_WerGetFlags, windows.CurrentProcess, uintptr(unsafe.Pointer(&werflags)))\n"
        "\tstdcall(_WerSetFlags, werflags|windows.WER_FAULT_REPORTING_NO_UI)\n"
        "}",
        "func preventErrorDialogs() {\n"
        "\tvar errormode uintptr\n"
        "\tif _GetErrorMode != nil {\n"
        "\t\terrormode = stdcall(_GetErrorMode)\n"
        "\t} else {\n"
        "\t\terrormode = stdcall(_SetErrorMode, 0)\n"
        "\t}\n"
        "\tstdcall(_SetErrorMode, errormode|windows.SEM_FAILCRITICALERRORS|windows.SEM_NOGPFAULTERRORBOX|windows.SEM_NOOPENFILEERRORBOX)\n\n"
        "\tif _WerGetFlags != nil && _WerSetFlags != nil {\n"
        "\t\tvar werflags uintptr\n"
        "\t\tstdcall(_WerGetFlags, windows.CurrentProcess, uintptr(unsafe.Pointer(&werflags)))\n"
        "\t\tstdcall(_WerSetFlags, werflags|windows.WER_FAULT_REPORTING_NO_UI)\n"
        "\t}\n"
        "}",
    )

    replace_once(
        sig_go,
        "func enableWER() {\n"
        "\t// re-enable Windows Error Reporting\n"
        "\terrormode := stdcall(_GetErrorMode)\n"
        "\tif errormode&windows.SEM_NOGPFAULTERRORBOX != 0 {\n"
        "\t\tstdcall(_SetErrorMode, errormode^windows.SEM_NOGPFAULTERRORBOX)\n"
        "\t}\n"
        "}",
        "func enableWER() {\n"
        "\t// re-enable Windows Error Reporting\n"
        "\tvar errormode uintptr\n"
        "\tif _GetErrorMode != nil {\n"
        "\t\terrormode = stdcall(_GetErrorMode)\n"
        "\t} else {\n"
        "\t\terrormode = stdcall(_SetErrorMode, 0)\n"
        "\t\tstdcall(_SetErrorMode, errormode)\n"
        "\t}\n"
        "\tif errormode&windows.SEM_NOGPFAULTERRORBOX != 0 {\n"
        "\t\tstdcall(_SetErrorMode, errormode^windows.SEM_NOGPFAULTERRORBOX)\n"
        "\t}\n"
        "}",
    )

    replace_once(
        sig_go,
        "\t} else {\n"
        "\t\tstdcall(_AddVectoredContinueHandler, 1, abi.FuncPCABI0(firstcontinuetramp))\n"
        "\t\tstdcall(_AddVectoredContinueHandler, 0, abi.FuncPCABI0(lastcontinuetramp))\n"
        "\t}",
        "\t} else if _AddVectoredContinueHandler != nil {\n"
        "\t\tstdcall(_AddVectoredContinueHandler, 1, abi.FuncPCABI0(firstcontinuetramp))\n"
        "\t\tstdcall(_AddVectoredContinueHandler, 0, abi.FuncPCABI0(lastcontinuetramp))\n"
        "\t}",
    )

    replace_once(
        sig_go,
        "\tstdcall(_RaiseFailFastException, uintptr(unsafe.Pointer(info)), uintptr(unsafe.Pointer(r)), windows.FAIL_FAST_GENERATE_EXCEPTION_ADDRESS)",
        "\tif _RaiseFailFastException != nil {\n"
        "\t\tstdcall(_RaiseFailFastException, uintptr(unsafe.Pointer(info)), uintptr(unsafe.Pointer(r)), windows.FAIL_FAST_GENERATE_EXCEPTION_ADDRESS)\n"
        "\t} else {\n"
        "\t\tstdcall(_ExitProcess, 2)\n"
        "\t}",
    )


def patch_netpoll_windows(goroot: str) -> None:
    np_go = os.path.join(goroot, "src", "runtime", "netpoll_windows.go")
    replace_once(
        np_go,
        "\tif delay != 0 {\n"
        "\t\tmp.blocked = true\n"
        "\t}\n"
        "\tif stdcall(_GetQueuedCompletionStatusEx, iocphandle, uintptr(unsafe.Pointer(&entries[0])), uintptr(n), uintptr(unsafe.Pointer(&n)), uintptr(wait), 0) == 0 {\n"
        "\t\tmp.blocked = false\n"
        "\t\terrno := getlasterror()\n"
        "\t\tif errno == windows.WAIT_TIMEOUT {\n"
        "\t\t\treturn gList{}, 0\n"
        "\t\t}\n"
        "\t\tprintln(\"runtime: GetQueuedCompletionStatusEx failed (errno=\", errno, \")\")\n"
        "\t\tthrow(\"runtime: netpoll failed\")\n"
        "\t}\n"
        "\tmp.blocked = false",
        "\tif delay != 0 {\n"
        "\t\tmp.blocked = true\n"
        "\t}\n"
        "\tif _GetQueuedCompletionStatusEx != nil {\n"
        "\t\tif stdcall(_GetQueuedCompletionStatusEx, iocphandle, uintptr(unsafe.Pointer(&entries[0])), uintptr(n), uintptr(unsafe.Pointer(&n)), uintptr(wait), 0) == 0 {\n"
        "\t\t\tmp.blocked = false\n"
        "\t\t\terrno := getlasterror()\n"
        "\t\t\tif errno == windows.WAIT_TIMEOUT {\n"
        "\t\t\t\treturn gList{}, 0\n"
        "\t\t\t}\n"
        "\t\t\tprintln(\"runtime: GetQueuedCompletionStatusEx failed (errno=\", errno, \")\")\n"
        "\t\t\tthrow(\"runtime: netpoll failed\")\n"
        "\t\t}\n"
        "\t} else {\n"
        "\t\tentries[0] = overlappedEntry{}\n"
        "\t\tif stdcall(_GetQueuedCompletionStatus, iocphandle, uintptr(unsafe.Pointer(&entries[0].qty)), uintptr(unsafe.Pointer(&entries[0].key)), uintptr(unsafe.Pointer(&entries[0].ov)), uintptr(wait)) == 0 && entries[0].ov == nil {\n"
        "\t\t\tmp.blocked = false\n"
        "\t\t\terrno := getlasterror()\n"
        "\t\t\tif errno == windows.WAIT_TIMEOUT {\n"
        "\t\t\t\treturn gList{}, 0\n"
        "\t\t\t}\n"
        "\t\t\tprintln(\"runtime: GetQueuedCompletionStatus failed (errno=\", errno, \")\")\n"
        "\t\t\tthrow(\"runtime: netpoll failed\")\n"
        "\t\t}\n"
        "\t\tn = 1\n"
        "\t}\n"
        "\tmp.blocked = false",
    )


def patch_sysrand(goroot: str) -> None:
    rand_go = os.path.join(goroot, "src", "crypto", "internal", "sysrand", "rand_windows.go")
    replace_once(
        rand_go,
        "package sysrand\n\nimport \"internal/syscall/windows\"\n\nfunc read(b []byte) error {\n\treturn windows.ProcessPrng(b)\n}\n",
        "package sysrand\n\n"
        "import (\n"
        "\t\"internal/syscall/windows\"\n"
        "\t\"syscall\"\n"
        "\t\"unsafe\"\n"
        ")\n\n"
        "var (\n"
        "\tmodadvapi32xp        = syscall.NewLazyDLL(\"advapi32.dll\")\n"
        "\tprocRtlGenRandomXP   = modadvapi32xp.NewProc(\"SystemFunction036\")\n"
        ")\n\n"
        "func read(b []byte) error {\n"
        "\tif err := windows.ProcessPrng(b); err == nil {\n"
        "\t\treturn nil\n"
        "\t}\n"
        "\tif len(b) == 0 {\n"
        "\t\treturn nil\n"
        "\t}\n"
        "\tr1, _, e1 := procRtlGenRandomXP.Call(uintptr(unsafe.Pointer(&b[0])), uintptr(len(b)))\n"
        "\tif r1 == 0 {\n"
        "\t\treturn e1\n"
        "\t}\n"
        "\treturn nil\n"
        "}\n",
    )


def patch_syscall_dll(goroot: str) -> None:
    dll_go = os.path.join(goroot, "src", "syscall", "dll_windows.go")
    replace_once(
        dll_go,
        "func loadsystemlibrary(filename *uint16) (uintptr, Errno) {\n"
        "\tconst _LOAD_LIBRARY_SEARCH_SYSTEM32 = 0x00000800\n"
        "\thandle, _, err := SyscallN(uintptr(__LoadLibraryExW), uintptr(unsafe.Pointer(filename)), 0, _LOAD_LIBRARY_SEARCH_SYSTEM32)\n"
        "\tif handle != 0 {\n"
        "\t\terr = 0\n"
        "\t}\n"
        "\treturn handle, err\n"
        "}",
        "func loadsystemlibrary(filename *uint16) (uintptr, Errno) {\n"
        "\tconst _LOAD_LIBRARY_SEARCH_SYSTEM32 = 0x00000800\n"
        "\thandle, _, err := SyscallN(uintptr(__LoadLibraryExW), uintptr(unsafe.Pointer(filename)), 0, _LOAD_LIBRARY_SEARCH_SYSTEM32)\n"
        "\tif handle == 0 {\n"
        "\t\treturn loadlibrary(filename)\n"
        "\t}\n"
        "\treturn handle, 0\n"
        "}",
    )


def main() -> int:
    if len(sys.argv) != 2:
        print(f"Usage: {sys.argv[0]} <GOROOT>", file=sys.stderr)
        return 2
    goroot = sys.argv[1]
    patch_pe(goroot)
    patch_os_windows(goroot)
    patch_signal_windows(goroot)
    patch_netpoll_windows(goroot)
    patch_sysrand(goroot)
    patch_syscall_dll(goroot)
    print(f"Successfully patched Go GOROOT at {goroot} for Windows XP (5.01).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
