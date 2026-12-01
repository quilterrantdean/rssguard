#pragma once

#include <Windows.h>
#include <atlstr.h>
#include <Shlwapi.h>
#include <Shlobj.h>
#include <stdarg.h>
#include <locale.h>
#include <algorithm>
#include <map>
#include <set>
#include <string>
#include <vector>
#include <utility>

#pragma comment(lib, "Shlwapi.lib")
#pragma comment(lib, "Shell32.lib")

#ifndef StaticStrLen
#define StaticStrLen(str) (_countof(str) - 1)
#endif

inline LSTATUS GetLastError_s() noexcept {
    DWORD err = GetLastError();
    return err ? static_cast<LSTATUS>(err) : ERROR_FUNCTION_FAILED;
}

class CHFile {
    HANDLE h_ = INVALID_HANDLE_VALUE;
public:
    CHFile() noexcept = default;
    CHFile(HANDLE h) noexcept : h_(h) {}
    CHFile(const CHFile&) = delete;
    CHFile& operator=(const CHFile&) = delete;
    CHFile(CHFile&& other) noexcept : h_(other.h_) { other.h_ = INVALID_HANDLE_VALUE; }
    ~CHFile() {
        if (!IsInvalid()) {
            CloseHandle(h_);
            h_ = INVALID_HANDLE_VALUE;
        }
    }
    bool IsInvalid() const noexcept {
        return h_ == INVALID_HANDLE_VALUE || h_ == nullptr;
    }
    operator HANDLE() const noexcept { return h_; }
};

class CHKEY {
    HKEY k_ = nullptr;
public:
    CHKEY() noexcept = default;
    CHKEY(HKEY k) noexcept : k_(k) {}
    CHKEY(const CHKEY&) = delete;
    CHKEY& operator=(const CHKEY&) = delete;
    ~CHKEY() {
        if (k_) {
            RegCloseKey(k_);
            k_ = nullptr;
        }
    }
    HKEY* operator&() noexcept { return &k_; }
    operator HKEY() const noexcept { return k_; }
};

#define _LM_CAT2(a, b) a##b
#define _LM_CAT(a, b) _LM_CAT2(a, b)
template <typename Fn>
struct _LMRunOnExitGuard {
    Fn fn;
    ~_LMRunOnExitGuard() { fn(); }
};
template <typename Fn>
inline _LMRunOnExitGuard<Fn> _lm_make_run_on_exit(Fn&& fn) {
    return { std::forward<Fn>(fn) };
}
#define RunOnExit(...) auto _LM_CAT(_lm_roe_, __LINE__) = _lm_make_run_on_exit(__VA_ARGS__)

inline CStringW StrFormat(LPCWSTR fmt, ...) {
    CStringW res;
    va_list args;
    va_start(args, fmt);
    res.FormatV(fmt, args);
    va_end(args);
    return res;
}

inline LPCWSTR StrSpet(LPCWSTR p) noexcept {
    return p + wcslen(p) + 1;
}

inline LSTATUS RegGetData(HKEY hKey, LPCWSTR subKey, LPCWSTR valName, CStringW& out) {
    DWORD type = 0;
    DWORD cb = 0;
    LSTATUS st = RegGetValueW(hKey, subKey, valName, RRF_RT_ANY, &type, nullptr, &cb);
    if (st != ERROR_SUCCESS) return st;
    if (cb == 0) {
        out.Empty();
        return ERROR_SUCCESS;
    }
    LPWSTR buf = out.GetBuffer(static_cast<int>(cb / sizeof(wchar_t)) + 2);
    st = RegGetValueW(hKey, subKey, valName, RRF_RT_ANY, &type, buf, &cb);
    out.ReleaseBuffer();
    return st;
}

inline BOOL IniGetValues(LPCWSTR szFile, LPCWSTR szSection, CStringW& out) {
    DWORD cap = 65536;
    for (;;) {
        LPWSTR buf = out.GetBuffer(static_cast<int>(cap));
        DWORD n = GetPrivateProfileSectionW(szSection, buf, cap, szFile);
        if (n < cap - 2) {
            out.ReleaseBufferSetLength(static_cast<int>(n + 1));
            return n > 0;
        }
        out.ReleaseBuffer(0);
        cap *= 2;
        if (cap > 16 * 1024 * 1024) return FALSE;
    }
}

inline BOOL IniReadString(LPCWSTR szFile, LPCWSTR szSection, LPCWSTR szKey, CStringW& out) {
    DWORD cap = 4096;
    LPWSTR buf = out.GetBuffer(static_cast<int>(cap));
    DWORD n = GetPrivateProfileStringW(szSection, szKey, L"", buf, cap, szFile);
    out.ReleaseBuffer(static_cast<int>(n));
    return n > 0;
}

inline LSTATUS CreateRoot(LPCWSTR szPath) {
    if (!szPath || !*szPath) return ERROR_INVALID_PARAMETER;
    CStringW dir(szPath);
    int slash = dir.ReverseFind(L'\\');
    int fslash = dir.ReverseFind(L'/');
    if (fslash > slash) slash = fslash;
    if (slash < 0) return ERROR_SUCCESS;
    dir = dir.Left(slash);
    dir.Replace(L'/', L'\\');
    if (dir.IsEmpty()) return ERROR_SUCCESS;
    int res = SHCreateDirectoryExW(nullptr, dir, nullptr);
    return (res == ERROR_SUCCESS || res == ERROR_ALREADY_EXISTS || res == ERROR_FILE_EXISTS)
               ? ERROR_SUCCESS
               : static_cast<LSTATUS>(res);
}

inline LSTATUS CreateFileByData(LPCWSTR szPath, const void* pData, DWORD cbData) {
    CreateRoot(szPath);
    HANDLE h = CreateFileW(szPath, GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (h == INVALID_HANDLE_VALUE) return GetLastError_s();
    DWORD written = 0;
    BOOL ok = (cbData == 0) ? TRUE : WriteFile(h, pData, cbData, &written, nullptr);
    LSTATUS err = ok ? ERROR_SUCCESS : GetLastError_s();
    CloseHandle(h);
    return err;
}

inline LSTATUS RunCmd(LPCWSTR szApp, const CStringW& szCmdLine, CStringW* pOut = nullptr) {
    SECURITY_ATTRIBUTES sa{};
    sa.nLength = sizeof(sa);
    sa.bInheritHandle = TRUE;

    HANDLE hRead = nullptr, hWrite = nullptr;
    if (pOut) {
        if (!CreatePipe(&hRead, &hWrite, &sa, 0)) return GetLastError_s();
        SetHandleInformation(hRead, HANDLE_FLAG_INHERIT, 0);
    }

    STARTUPINFOW si{};
    si.cb = sizeof(si);
    if (pOut) {
        si.dwFlags = STARTF_USESTDHANDLES;
        si.hStdOutput = hWrite;
        si.hStdError = hWrite;
        si.hStdInput = GetStdHandle(STD_INPUT_HANDLE);
    }

    CStringW cmdMutable = szCmdLine;
    PROCESS_INFORMATION pi{};
    BOOL ok = CreateProcessW(szApp, cmdMutable.GetBuffer(), nullptr, nullptr, pOut ? TRUE : FALSE,
                             CREATE_UNICODE_ENVIRONMENT, nullptr, nullptr, &si, &pi);
    cmdMutable.ReleaseBuffer();
    if (hWrite) CloseHandle(hWrite);

    if (!ok) {
        if (hRead) CloseHandle(hRead);
        return GetLastError_s();
    }

    if (pOut && hRead) {
        CStringA raw;
        char buf[4096];
        DWORD nr = 0;
        while (ReadFile(hRead, buf, sizeof(buf), &nr, nullptr) && nr > 0) {
            raw.Append(buf, static_cast<int>(nr));
        }
        CloseHandle(hRead);
        *pOut = CStringW(raw);
    }

    WaitForSingleObject(pi.hProcess, INFINITE);
    DWORD exitCode = 0;
    GetExitCodeProcess(pi.hProcess, &exitCode);
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
    return static_cast<LSTATUS>(exitCode);
}

inline LSTATUS DeleteDirectory(LPCWSTR szDir) {
    CStringW pattern(szDir);
    if (!pattern.IsEmpty() && pattern[pattern.GetLength() - 1] != L'\\') {
        pattern += L'\\';
    }
    WIN32_FIND_DATAW fd{};
    HANDLE hFind = FindFirstFileW(pattern + L"*", &fd);
    if (hFind != INVALID_HANDLE_VALUE) {
        do {
            if (wcscmp(fd.cFileName, L".") == 0 || wcscmp(fd.cFileName, L"..") == 0) continue;
            CStringW child = pattern + fd.cFileName;
            if (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) {
                DeleteDirectory(child);
            } else {
                SetFileAttributesW(child, FILE_ATTRIBUTE_NORMAL);
                DeleteFileW(child);
            }
        } while (FindNextFileW(hFind, &fd));
        FindClose(hFind);
    }
    return RemoveDirectoryW(szDir) ? ERROR_SUCCESS : GetLastError_s();
}

inline PIMAGE_NT_HEADERS RtlImageNtHeader(PVOID Base) noexcept {
    if (!Base) return nullptr;
    auto dos = static_cast<PIMAGE_DOS_HEADER>(Base);
    if (dos->e_magic != IMAGE_DOS_SIGNATURE) return nullptr;
    auto nt = reinterpret_cast<PIMAGE_NT_HEADERS>(static_cast<BYTE*>(Base) + dos->e_lfanew);
    if (nt->Signature != IMAGE_NT_SIGNATURE) return nullptr;
    return nt;
}

inline PIMAGE_DATA_DIRECTORY IMAGE_FIRST_DIRECTORY(PIMAGE_NT_HEADERS nt) noexcept {
    if (!nt) return nullptr;
    if (nt->OptionalHeader.Magic == IMAGE_NT_OPTIONAL_HDR64_MAGIC) {
        return reinterpret_cast<PIMAGE_NT_HEADERS64>(nt)->OptionalHeader.DataDirectory;
    }
    return reinterpret_cast<PIMAGE_NT_HEADERS32>(nt)->OptionalHeader.DataDirectory;
}

inline PVOID RtlImageRvaToVa(PIMAGE_NT_HEADERS NtHeaders, PVOID Base, ULONG Rva, PIMAGE_SECTION_HEADER* LastRvaSection) noexcept {
    if (!NtHeaders || !Base || Rva == 0) return nullptr;
    PIMAGE_SECTION_HEADER sec = IMAGE_FIRST_SECTION(NtHeaders);
    WORD num = NtHeaders->FileHeader.NumberOfSections;
    for (WORD i = 0; i < num; ++i, ++sec) {
        DWORD span = sec->Misc.VirtualSize ? sec->Misc.VirtualSize : sec->SizeOfRawData;
        if (Rva >= sec->VirtualAddress && Rva < sec->VirtualAddress + span) {
            if (LastRvaSection) *LastRvaSection = sec;
            return static_cast<BYTE*>(Base) + sec->PointerToRawData + (Rva - sec->VirtualAddress);
        }
    }
    return nullptr;
}
