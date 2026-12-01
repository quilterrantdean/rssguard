<#
.SYNOPSIS
  End-to-end Windows XP (x86 32-bit, subsystem 5.01) build of RSS Guard and all dependencies,
  optimized for Intel Pentium 4 HT Prescott (SSE/SSE2/SSE3, -march=prescott -mtune=prescott -mfpmath=sse).

.DESCRIPTION
  Builds all stages from repository-vendored sources (plus Qt 5.15.19 LTS fetched/cached in CI):
    1. LibMaker, YY-Thunks (5.1.2600.0 x86), VC-LTL5 (5.1.2600.0 Win32 msvcrt mode)
    2. zlib 1.3.1 (clang-cl + Prescott + VC-LTL5 + YY-Thunks)
    3. OpenSSL 3.0.15 (clang-cl + Prescott + nasm + VC-LTL5 + YY-Thunks)
    4. MariaDB Connector/C 3.4.3 (clang-cl + Prescott + VC-LTL5 + YY-Thunks)
    5. Qt 5.15.19 LTS (qtbase, qtsvg, qtimageformats, qtmultimedia, qtwinextras, qttools, qttranslations) + qsqlmysql
    6. Patched Go (>= 1.26) SDK for Windows XP 386 SSE2 + article-extractor vendor
    7. RSS Guard (text viewer, QtMultimedia, compressed sitemaps, plugins, article-extractor)
    8. Staging (windeployqt + runtime DLLs, removing x64 redist/clang-format) & PE/XP API verification
    9. Packaging (.7z portable archive + NSIS .exe installer)
#>
param(
  [string]$WorkRoot = "",
  [string]$QtInstallDir = "",
  [switch]$SkipQtIfPresent,
  [switch]$BuildQtOnly
)

$ErrorActionPreference = "Stop"
$PSNativeCommandUseErrorActionPreference = $true

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
if (-not $WorkRoot) {
  $WorkRoot = Join-Path $RepoRoot "build-xp"
}
if (-not $QtInstallDir) {
  $QtInstallDir = Join-Path $WorkRoot "qt5-xp-prescott"
}

$PrefixDir = Join-Path $WorkRoot "prefix"
$PrescottCFlags = "-m32 /clang:-march=prescott /clang:-mtune=prescott /clang:-mfpmath=sse"
$YYDllLinkFlags = "/SUBSYSTEM:WINDOWS,5.01 /OSVERSION:5.01 /INCLUDE:_DllMainCRTStartupForYY_Thunks@12 /ENTRY:DllMainCRTStartupForYY_Thunks /ALTERNATENAME:_YY_ThunksOriginalDllMainCRTStartup@12=__DllMainCRTStartup@12"

New-Item -ItemType Directory -Force -Path $WorkRoot, $PrefixDir | Out-Null

function Invoke-Checked {
  param([string]$FilePath, [string[]]$Arguments, [string]$WorkingDirectory = "")
  Write-Host ">>> $FilePath $($Arguments -join ' ')"
  if ($WorkingDirectory) {
    Push-Location $WorkingDirectory
  }
  try {
    & $FilePath @Arguments
    if ($LASTEXITCODE -ne 0) {
      throw "Command failed with exit code ${LASTEXITCODE}: $FilePath $($Arguments -join ' ')"
    }
  }
  finally {
    if ($WorkingDirectory) {
      Pop-Location
    }
  }
}

# ---------------------------------------------------------------------------
# Stage 0: Initialize VS 2022 x86 Dev Shell & locate LLVM / Perl / NASM / Tools
# ---------------------------------------------------------------------------
Write-Host "=== Stage 0: Initializing x86 build environment ==="
$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
if (-not (Test-Path $vswhere)) {
  throw "vswhere.exe not found at $vswhere"
}
$vsPath = & $vswhere -latest -prerelease -property installationPath
if (-not $vsPath) {
  throw "Visual Studio installation not found."
}
$devShell = Join-Path $vsPath "Common7\Tools\Launch-VsDevShell.ps1"
& $devShell -Arch x86 -HostArch amd64 -SkipAutomaticLocation

# Add VS-bundled CMake/Ninja if present, and prefer 64-bit host LLVM (clang-cl / lld-link / llvm-lib).
foreach ($vsToolDir in @(
  (Join-Path $vsPath "Common7\IDE\CommonExtensions\Microsoft\CMake\Ninja"),
  (Join-Path $vsPath "Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin")
)) {
  if (Test-Path $vsToolDir) {
    $env:PATH = "$vsToolDir;$env:PATH"
  }
}

$llvmCandidates = @(
  "C:\Program Files\LLVM\bin",
  (Join-Path $vsPath "VC\Tools\Llvm\x64\bin"),
  (Join-Path $vsPath "VC\Tools\Llvm\bin")
)
foreach ($cand in $llvmCandidates) {
  if (Test-Path (Join-Path $cand "clang-cl.exe")) {
    $env:PATH = "$cand;$env:PATH"
    Write-Host "Using LLVM toolchain from: $cand"
    break
  }
}

# Prefer Strawberry Perl over MSYS/Git Perl for OpenSSL Configure on Windows.
foreach ($perlDir in @("C:\Strawberry\perl\bin", "C:\Perl64\bin", "C:\Perl\bin")) {
  if (Test-Path (Join-Path $perlDir "perl.exe")) {
    $env:PATH = "$perlDir;$env:PATH"
    break
  }
}

foreach ($nasmDir in @("C:\Program Files\NASM", "C:\nasm", "C:\ProgramData\chocolatey\bin")) {
  if (Test-Path (Join-Path $nasmDir "nasm.exe")) {
    $env:PATH = "$nasmDir;$env:PATH"
    break
  }
}

foreach ($tool in @("clang-cl", "lld-link", "llvm-lib", "cmake", "ninja", "nmake", "msbuild", "perl", "nasm", "python")) {
  $cmd = Get-Command $tool -ErrorAction SilentlyContinue
  if (-not $cmd) {
    throw "Required tool '$tool' not found in PATH."
  }
  Write-Host "  $tool -> $($cmd.Source)"
}

# ---------------------------------------------------------------------------
# Stage 1: Build LibMaker, YY-Thunks (5.1.2600.0 x86), and VC-LTL5 (5.1.2600.0 Win32)
# ---------------------------------------------------------------------------
Write-Host "=== Stage 1: Building LibMaker, YY-Thunks, and VC-LTL5 (5.1.2600.0 x86) ==="

$LibMakerRoot = Join-Path $RepoRoot "third_party\libmaker"
$YYThunksRoot = Join-Path $RepoRoot "third_party\yy-thunks"
$VCLTLRoot = Join-Path $RepoRoot "third_party\vc-ltl5"

$LibMakerExe = Join-Path $WorkRoot "tools\LibMaker.exe"
if (-not (Test-Path $LibMakerExe)) {
  New-Item -ItemType Directory -Force -Path (Split-Path $LibMakerExe) | Out-Null
  Invoke-Checked "msbuild" @(
    (Join-Path $LibMakerRoot "LibMaker.sln"),
    "/t:Build",
    "/p:Configuration=Release",
    "/p:Platform=x86",
    "/m",
    "/nologo"
  )
  $builtLibMaker = Get-ChildItem -Path $LibMakerRoot -Filter "LibMaker.exe" -Recurse | Select-Object -First 1
  if (-not $builtLibMaker) {
    throw "LibMaker.exe was not produced."
  }
  Copy-Item $builtLibMaker.FullName $LibMakerExe -Force
}

$VCLTLToolsDir = Join-Path $VCLTLRoot "Tools"
Copy-Item $LibMakerExe (Join-Path $VCLTLToolsDir "LibMaker.exe") -Force

# Build YY-Thunks 5.1.2600.0 x86 libraries (with SSE2/Prescott-compatible optimization)
$YYLibDir = Join-Path $WorkRoot "yy-thunks\Lib\5.1.2600.0\x86"
$YYObjDir = Join-Path $WorkRoot "yy-thunks\objs\x86"
if (-not (Test-Path (Join-Path $YYLibDir "kernel32.lib"))) {
  New-Item -ItemType Directory -Force -Path $YYLibDir, $YYObjDir | Out-Null

  # Generate YY_Thunks_List.hpp inside src\Thunks\ in exact YY-Thunks.UnitTest.vcxproj ClInclude order
  $thunksSrcDir = Join-Path $YYThunksRoot "src"
  $listHeader = Join-Path $thunksSrcDir "Thunks\YY_Thunks_List.hpp"
  $orderedThunks = @(
    "Thunks/api-ms-win-appmodel-runtime.hpp",
    "Thunks/api-ms-win-core-com.hpp",
    "Thunks/api-ms-win-core-handle.hpp",
    "Thunks/api-ms-win-core-kernel32-legacy.hpp",
    "Thunks/api-ms-win-core-processtopology.hpp",
    "Thunks/api-ms-win-core-rtlsupport.hpp",
    "Thunks/api-ms-win-core-windowserrorreporting.hpp",
    "Thunks/api-ms-win-core-xstate.hpp",
    "Thunks/api-ms-win-eventing-provider.hpp",
    "Thunks/api-ms-win-power-base.hpp",
    "Thunks/api-ms-win-security-base.hpp",
    "Thunks/api-ms-win-security-cpwl.hpp",
    "Thunks/bcrypt.hpp",
    "Thunks/BCryptPrimitives.hpp",
    "Thunks/bluetoothapis.hpp",
    "Thunks/CfgMgr32.hpp",
    "Thunks/credui.hpp",
    "Thunks/Crypt32.hpp",
    "Thunks/d3d11.hpp",
    "Thunks/d3d12.hpp",
    "Thunks/d3d9.hpp",
    "Thunks/dbghelp.hpp",
    "Thunks/dcomp.hpp",
    "Thunks/DllMainCRTStartup.hpp",
    "Thunks/dnsapi.hpp",
    "Thunks/dwmapi.hpp",
    "Thunks/dwrite.hpp",
    "Thunks/dxgi.hpp",
    "Thunks/dxva2.hpp",
    "Thunks/esent.hpp",
    "Thunks/ext-ms-win-ntuser-gui.hpp",
    "Thunks/ext-ms-win-ntuser-misc.hpp",
    "Thunks/ext-ms-win-ntuser-powermanagement.hpp",
    "Thunks/ext-ms-win-ntuser-sysparams-ext.hpp",
    "Thunks/ext-ms-win-ntuser-window.hpp",
    "Thunks/ext-ms-win-rtcore-ntuser-wmpointer.hpp",
    "Thunks/ext-ms-win-shell-shell32.hpp",
    "Thunks/Iphlpapi.hpp",
    "Thunks/mf.hpp",
    "Thunks/mfplat.hpp",
    "Thunks/mfreadwrite.hpp",
    "Thunks/mmdevapi.hpp",
    "Thunks/ncrypy.hpp",
    "Thunks/ndfapi.hpp",
    "Thunks/netapi32.hpp",
    "Thunks/ntdll.hpp",
    "Thunks/Pdh.hpp",
    "Thunks/powrprof.hpp",
    "Thunks/PropSys.hpp",
    "Thunks/UIAutomationCore.hpp",
    "Thunks/userenv.hpp",
    "Thunks/uxtheme.hpp",
    "Thunks/wevtapi.hpp",
    "Thunks/WinHttp.hpp",
    "Thunks/WinUsb.hpp",
    "Thunks/api-ms-win-core-datetime.hpp",
    "Thunks/api-ms-win-core-errorhandling.hpp",
    "Thunks/api-ms-win-core-fibers.hpp",
    "Thunks/api-ms-win-core-file.hpp",
    "Thunks/api-ms-win-core-interlocked.hpp",
    "Thunks/api-ms-win-core-io.hpp",
    "Thunks/api-ms-win-core-libraryloader.hpp",
    "Thunks/api-ms-win-core-localization.hpp",
    "Thunks/api-ms-win-core-memory.hpp",
    "Thunks/api-ms-win-core-namedpipe.hpp",
    "Thunks/api-ms-win-core-path.hpp",
    "Thunks/api-ms-win-core-processthreads.hpp",
    "Thunks/api-ms-win-core-processtopology-obsolete.hpp",
    "Thunks/api-ms-win-core-psapi.hpp",
    "Thunks/api-ms-win-core-realtime.hpp",
    "Thunks/api-ms-win-core-registry.hpp",
    "Thunks/api-ms-win-core-string.hpp",
    "Thunks/api-ms-win-core-synch.hpp",
    "Thunks/api-ms-win-core-sysinfo.hpp",
    "Thunks/api-ms-win-core-systemtopology.hpp",
    "Thunks/api-ms-win-core-threadpool.hpp",
    "Thunks/api-ms-win-core-timezone.hpp",
    "Thunks/api-ms-win-core-util.hpp",
    "Thunks/api-ms-win-core-version.hpp",
    "Thunks/api-ms-win-core-winrt-error.hpp",
    "Thunks/api-ms-win-core-winrt-string.hpp",
    "Thunks/api-ms-win-core-winrt.hpp",
    "Thunks/api-ms-win-core-wow64.hpp",
    "Thunks/kernel32.hpp",
    "Thunks/psapi.hpp",
    "Thunks/SetupAPI.hpp",
    "Thunks/shell32.hpp",
    "Thunks/shlwapi.hpp",
    "Thunks/user32.hpp",
    "Thunks/WS2_32.hpp",
    "Thunks/shcore.hpp",
    "Thunks/api-ms-win-shcore-sysinfo.hpp"
  )
  $thunkIncludes = $orderedThunks | ForEach-Object { "#include `"$_`"" }
  Set-Content -Path $listHeader -Value ($thunkIncludes -join "`r`n") -Encoding UTF8

  $yyIncSaved = $env:INCLUDE
  $env:INCLUDE = "$thunksSrcDir\Thunks;$thunksSrcDir\Shared;$thunksSrcDir;$env:INCLUDE"
  try {
    $yyWinXPObj = Join-Path $YYLibDir "YY_Thunks_for_5.1.2600.0.obj"
    $yyStandaloneObj = Join-Path $YYObjDir "YY_Thunks_for_WinXP.obj"

    $yyCommonCl = @(
      "/O1", "/Os", "/Oi", "/GS-", "/std:c++17", "/execution-charset:utf-8",
      "/Zc:sizedDealloc-", "/Zc:tlsGuards-", "/Zc:alignedNew-", "/arch:SSE2",
      "/Z7", "/MT", "/Zl", "/c", "/DNDEBUG", "/DYY_Thunks_Target=__WindowsNT5_1"
    )

    # Standalone obj
    Invoke-Checked "cl.exe" ($yyCommonCl + @("/Fo$yyStandaloneObj", "$thunksSrcDir\Thunks\YY_Thunks.cpp"))
    Invoke-Checked $LibMakerExe @(
      "FixObj", $yyStandaloneObj,
      "/WeakExternFix:__security_cookie=4",
      "/WeakExternFix:__acrt_atexit_table=4",
      "/WeakExternFix:__pfnDllMainCRTStartupForYY_Thunks=4",
      "/WeakExternFix:__YY_Thunks_Disable_Rreload_Dlls=4",
      "/WeakExternFix:__pfnYY_Thunks_CustomLoadLibrary=4"
    )
    foreach ($defName in @("PSAPI2Kernel32.def", "esent.def")) {
      Invoke-Checked $LibMakerExe @("AppendWeak", "/MACHINE:x86", "/DEF:$thunksSrcDir\def\x86\$defName", "/OUT:$yyStandaloneObj")
    }

    # Library obj for BuildYY_ThunksLibraries
    Invoke-Checked "cl.exe" ($yyCommonCl + @("/D__APPLY_CHROMIUM_WORKAROUNDS", "/D__USING_NTDLL_LIB", "/D__FALLBACK_PREFIX=YY_Thunks_", "/Fo$yyWinXPObj", "$thunksSrcDir\Thunks\YY_Thunks.cpp"))
    Invoke-Checked $LibMakerExe @(
      "FixObj", $yyWinXPObj,
      "/WeakExternFix:__security_cookie=4",
      "/WeakExternFix:__acrt_atexit_table=4",
      "/WeakExternFix:__pfnDllMainCRTStartupForYY_Thunks=4",
      "/WeakExternFix:__YY_Thunks_Disable_Rreload_Dlls=4",
      "/WeakExternFix:__pfnYY_Thunks_CustomLoadLibrary=4"
    )
    foreach ($defName in @("PSAPI2Kernel32.def", "esent.def")) {
      Invoke-Checked $LibMakerExe @("AppendWeak", "/MACHINE:x86", "/DEF:$thunksSrcDir\def\x86\$defName", "/OUT:$yyWinXPObj")
    }

    $sdkUmX86 = Join-Path $env:WindowsSdkDir "Lib\$($env:WindowsSDKLibVersion)um\x86"
    if (-not (Test-Path $sdkUmX86)) {
      throw "Windows SDK um\x86 directory not found: $sdkUmX86"
    }
    Invoke-Checked $LibMakerExe @("/PREFIX:YY_Thunks_", "BuildYY_ThunksLibraries", $yyWinXPObj, $sdkUmX86, $YYLibDir)
    $k32Path = Join-Path $YYLibDir "kernel32.lib"
    if (-not (Test-Path $k32Path)) {
      throw "YY-Thunks kernel32.lib was not created at $k32Path"
    }
    $k32Members = (& lib.exe /nologo /list $k32Path) -join "`n"
    if ($k32Members -notmatch 'KERNEL32\.dll') {
      throw "YY-Thunks kernel32.lib is missing KERNEL32.dll import members!"
    }
    Write-Host "Verified YY-Thunks kernel32.lib ($([Math]::Round((Get-Item $k32Path).Length / 1KB)) KB)."
  }
  finally {
    $env:INCLUDE = $yyIncSaved
  }
}

# Build VC-LTL5 (5.1.2600.0 Win32 msvcrt mode)
$VCLTLLibDir = Join-Path $VCLTLRoot "TargetPlatform\5.1.2600.0\lib\Win32"
if (-not (Test-Path (Join-Path $VCLTLLibDir "libucrt.lib"))) {
  $xpToolsDir = Join-Path $VCLTLToolsDir "5.1.2600.0\Win32"
  $libUcrtShared = Join-Path $xpToolsDir "libucrt_shared.lib"
  if (-not (Test-Path $libUcrtShared)) {
    $buildCmd = Join-Path $xpToolsDir "Build_libucrt_shared.cmd"
    $sdk19041 = Join-Path $env:WindowsSdkDir "Lib\10.0.19041.0\ucrt\x86\libucrt.lib"
    $sdkCurrent = Join-Path $env:WindowsSdkDir "Lib\$($env:WindowsSDKLibVersion)ucrt\x86\libucrt.lib"
    $srcLibUcrt = if (Test-Path $sdk19041) { $sdk19041 } else { $sdkCurrent }
    if (-not (Test-Path $srcLibUcrt)) {
      throw "Windows SDK x86 libucrt.lib not found at $srcLibUcrt"
    }
    Write-Host "Preparing $libUcrtShared from $srcLibUcrt..."
    Copy-Item $srcLibUcrt $libUcrtShared -Force

    # Extract uncommented /remove: object suffixes from Build_libucrt_shared.cmd and match against actual archive members.
    $removeTargets = @()
    foreach ($line in Get-Content $buildCmd) {
      if ($line -match '^\s*lib\s+"%libfile%"\s+/remove:(.+)$') {
        $objPath = $matches[1].Trim()
        # Keep suffix starting from 'minkernel\' or filename fallback
        if ($objPath -match '(desktopcrt\\.+|appcrt\\.+|startup\\.+|tran\\.+|misc\\.+|crtw32\\.+)$') {
          $removeTargets += $matches[1].ToLowerInvariant()
        }
        $removeTargets += ("\" + [System.IO.Path]::GetFileName($objPath).ToLowerInvariant())
      }
    }
    $removeSuffixes = $removeTargets | Select-Object -Unique
    $members = & lib.exe /nologo /list $libUcrtShared
    $toRemove = @()
    foreach ($m in $members) {
      $ml = $m.Trim().ToLowerInvariant()
      foreach ($suf in $removeSuffixes) {
        if ($ml.EndsWith($suf)) {
          $toRemove += $m.Trim()
          break
        }
      }
    }
    Write-Host "Removing $($toRemove.Count) CRT objects from libucrt_shared.lib..."
    for ($i = 0; $i -lt $toRemove.Count; $i += 40) {
      $batch = $toRemove[$i..([Math]::Min($i + 39, $toRemove.Count - 1))]
      $args = @("/nologo", $libUcrtShared) + ($batch | ForEach-Object { "/remove:$_" })
      & lib.exe @args | Out-Null
    }
  }

  foreach ($proj in @("vcruntime.msvcrt\vcruntime.msvcrt.vcxproj", "ucrtbase.msvcrt\ucrtbase.msvcrt.vcxproj")) {
    foreach ($cfg in @("Static", "Dynamic")) {
      Invoke-Checked "msbuild" @(
        (Join-Path $VCLTLRoot $proj),
        "/t:Build",
        "/p:Configuration=$cfg",
        "/p:Platform=Win32",
        "/p:WindowsTargetPlatformMinVersion=5.1.2600.0",
        "/p:SolutionDir=$VCLTLRoot\",
        "/m",
        "/nologo"
      )
    }
  }
}

$libucrtCheck = (& dumpbin /linkermember:1 (Join-Path $VCLTLLibDir "libucrt.lib")) | Select-String "gmtime"
Write-Host "libucrt.lib gmtime linker members: $($libucrtCheck -join ', ')"
if (-not ($libucrtCheck | Where-Object { $_ -match '\b_gmtime\b' })) {
  throw "VC-LTL5 libucrt.lib is missing _gmtime! Found: $($libucrtCheck -join ', ')"
}

# Activate VC-LTL5 (5.1.2600.0) and YY-Thunks (5.1.2600.0 x86) globally for all following stages!
$env:WindowsTargetPlatformMinVersion = "5.1.2600.0"
$env:SupportLTL = "msvcrt"
$env:VC_LTL_Root = $VCLTLRoot
& (Join-Path $VCLTLRoot "config\config.ps1")
$env:LIB = "$YYLibDir;$env:LIB"

Write-Host "Active INCLUDE = $env:INCLUDE"
Write-Host "Active LIB     = $env:LIB"

# Quick smoke check: verify activated VC-LTL5 + YY-Thunks link with clang-cl + link.exe (both EXE and minimal DLL)
$smokeDir = Join-Path $WorkRoot "smoke-test"
New-Item -ItemType Directory -Force -Path $smokeDir | Out-Null
$smokeC = Join-Path $smokeDir "smoke.c"
$smokeObj = Join-Path $smokeDir "smoke.obj"
$smokeMsvc = Join-Path $smokeDir "smoke_msvc.exe"
Set-Content -Path $smokeC -Value "#include <time.h>`n#include <windows.h>`nint main(void){ struct tm t; time_t x=0; gmtime_s(&t,&x); return (int)GetTickCount64(); }`n" -Encoding ASCII
Invoke-Checked "clang-cl" @("-m32", "/clang:-march=prescott", "/clang:-mtune=prescott", "/clang:-mfpmath=sse", "/MT", "/c", $smokeC, "/Fo$smokeObj")
Invoke-Checked "link.exe" @("/nologo", "/MACHINE:X86", "/SUBSYSTEM:CONSOLE,5.01", "/OSVERSION:5.01", $smokeObj, "kernel32.lib", "/OUT:$smokeMsvc")
$smokeDllC = Join-Path $smokeDir "smokedll.c"
$smokeDllObj = Join-Path $smokeDir "smokedll.obj"
$smokeDll = Join-Path $smokeDir "smokedll.dll"
Set-Content -Path $smokeDllC -Value "#include <string.h>`n__declspec(dllexport) int foo(const char* s){ return (int)strlen(s); }`n" -Encoding ASCII
Invoke-Checked "clang-cl" @("-m32", "/clang:-march=prescott", "/clang:-mtune=prescott", "/clang:-mfpmath=sse", "/MT", "/O2", "/c", $smokeDllC, "/Fo$smokeDllObj")
Invoke-Checked "link.exe" (@("/nologo", "/DLL", "/MACHINE:X86") + ($YYDllLinkFlags -split ' ') + @($smokeDllObj, "kernel32.lib", "/OUT:$smokeDll"))

$ToolchainFile = Join-Path $PSScriptRoot "toolchain-clangcl-winxp-prescott.cmake"

# ---------------------------------------------------------------------------
# Stage 2: Build zlib 1.3.1 (Prescott + XP)
# ---------------------------------------------------------------------------
Write-Host "=== Stage 2: Building zlib 1.3.1 ==="
$ZlibBuild = Join-Path $WorkRoot "zlib-build"
if (-not (Test-Path (Join-Path $PrefixDir "bin\zlib.dll"))) {
  Invoke-Checked "cmake" @(
    "-G", "Ninja",
    "-S", (Join-Path $RepoRoot "third_party\zlib"),
    "-B", $ZlibBuild,
    "-DCMAKE_TOOLCHAIN_FILE=$ToolchainFile",
    "-DCMAKE_BUILD_TYPE=Release",
    "-DCMAKE_INSTALL_PREFIX=$PrefixDir",
    "-DZLIB_BUILD_EXAMPLES=OFF"
  )
  Invoke-Checked "cmake" @("--build", $ZlibBuild, "--parallel")
  Invoke-Checked "cmake" @("--install", $ZlibBuild)
}

# ---------------------------------------------------------------------------
# Stage 3: Build OpenSSL 3.0.15 (Prescott + XP)
# ---------------------------------------------------------------------------
Write-Host "=== Stage 3: Building OpenSSL 3.0.15 ==="
$OpenSslBuild = Join-Path $WorkRoot "openssl-build"
$OpenSslInstall = $PrefixDir
if (-not (Test-Path (Join-Path $OpenSslInstall "bin\libcrypto-3.dll"))) {
  New-Item -ItemType Directory -Force -Path $OpenSslBuild | Out-Null
  $OpenSslSrc = Join-Path $RepoRoot "third_party\openssl"
  $prefixFwd = $OpenSslInstall -replace '\\', '/'
  $StrawberryPerl = "C:\Strawberry\perl\bin\perl.exe"
  $PerlExe = if (Test-Path $StrawberryPerl) {
    $env:PATH = "C:\Strawberry\perl\bin;$env:PATH"
    $StrawberryPerl
  } else {
    "perl"
  }
  Invoke-Checked $PerlExe @(
    (Join-Path $OpenSslSrc "Configure"),
    "VC-WIN32",
    "shared",
    "no-tests",
    "no-uplink",
    "--prefix=$prefixFwd",
    "--openssldir=$prefixFwd/ssl"
  ) $OpenSslBuild

  # Patch generated NMake makefile to use clang-cl (Prescott), lld-link, llvm-lib, /MT, and XP 5.01 + YY-Thunks DLL entry.
  $mkPath = Join-Path $OpenSslBuild "makefile"
  $mk = Get-Content -Path $mkPath -Raw
  $mk = $mk -replace '(?m)^CC=.*$', 'CC="clang-cl"'
  $mk = $mk -replace '(?m)^LD=.*$', 'LD="link"'
  $mk = $mk -replace '(?m)^AR=.*$', 'AR="lib"'
  $mk = $mk -replace '(?m)^CFLAGS=(.*)$', "CFLAGS=`$1 $PrescottCFlags"
  $mk = $mk -replace '/MD\b', '/MT'
  $mk = $mk -replace '/subsystem:console', '/SUBSYSTEM:CONSOLE,5.01 /OSVERSION:5.01'
  $mk = $mk -replace '(?m)^BIN_LDFLAGS=(.*)$', 'BIN_LDFLAGS=$1 /MACHINE:X86 /SUBSYSTEM:CONSOLE,5.01 /OSVERSION:5.01'
  $mk = $mk -replace '(?m)^LIB_LDFLAGS=(.*)$', ('LIB_LDFLAGS=$1 /MACHINE:X86 ' + $YYDllLinkFlags)
  $mk = $mk -replace '(?m)^DSO_LDFLAGS=(.*)$', ('DSO_LDFLAGS=$1 /MACHINE:X86 ' + $YYDllLinkFlags)
  $mk = $mk -replace '(?m)^EX_LIBS=(.*)$', 'EX_LIBS=$1 kernel32.lib'
  Set-Content -Path $mkPath -Value $mk -Encoding ASCII

  Invoke-Checked "nmake" @("build_libs") $OpenSslBuild
  Invoke-Checked "nmake" @("install_sw") $OpenSslBuild
}

# ---------------------------------------------------------------------------
# Stage 4: Build MariaDB Connector/C 3.4.3 (Prescott + XP)
# ---------------------------------------------------------------------------
Write-Host "=== Stage 4: Building MariaDB Connector/C 3.4.3 ==="
$MariaBuild = Join-Path $WorkRoot "mariadb-build"
if (-not (Test-Path (Join-Path $PrefixDir "lib\mariadb\libmariadb.lib")) -and -not (Test-Path (Join-Path $PrefixDir "lib\libmariadb.lib"))) {
  Invoke-Checked "cmake" @(
    "-G", "Ninja",
    "-S", (Join-Path $RepoRoot "third_party\mariadb-connector-c"),
    "-B", $MariaBuild,
    "-DCMAKE_TOOLCHAIN_FILE=$ToolchainFile",
    "-DCMAKE_BUILD_TYPE=Release",
    "-DCMAKE_INSTALL_PREFIX=$PrefixDir",
    "-DCMAKE_PREFIX_PATH=$PrefixDir",
    "-DWITH_EXTERNAL_ZLIB=ON",
    "-DZLIB_ROOT=$PrefixDir",
    "-DWITH_SSL=OPENSSL",
    "-DOPENSSL_ROOT_DIR=$PrefixDir",
    "-DWITH_CURL=OFF",
    "-DWITH_UNIT_TESTS=OFF",
    "-DWITH_MSI=OFF",
    "-DWITH_SIGNCODE=OFF"
  )
  Invoke-Checked "cmake" @("--build", $MariaBuild, "--parallel")
  Invoke-Checked "cmake" @("--install", $MariaBuild)
}

# ---------------------------------------------------------------------------
# Stage 5: Build Qt 5.15.19 LTS (Prescott + XP, desktop OpenGL, SSE2/SSE3)
# ---------------------------------------------------------------------------
Write-Host "=== Stage 5: Qt 5.15.19 LTS (WinXP + Prescott) ==="
$QtCoreDll = Join-Path $QtInstallDir "bin\Qt5Core.dll"
$QtQmlDll = Join-Path $QtInstallDir "bin\Qt5Qml.dll"
$QSqlMysqlDll = Join-Path $QtInstallDir "plugins\sqldrivers\qsqlmysql.dll"

# Ensure Qt build tools (qvkgen, moc, rcc, lrelease, etc.) can load zlib.dll / OpenSSL / MariaDB DLLs during Stage 5.
$env:PATH = "$(Join-Path $PrefixDir 'bin');$(Join-Path $PrefixDir 'lib\mariadb');$env:PATH"
$qtMakeTool = if (Get-Command jom -ErrorAction SilentlyContinue) { "jom" } else { "nmake" }
Write-Host "Using Qt build make tool: $qtMakeTool"

if ($SkipQtIfPresent -and (Test-Path $QtCoreDll) -and (Test-Path $QtQmlDll) -and (Test-Path $QSqlMysqlDll) -and -not (Test-Path (Join-Path $QtInstallDir "plugins\mediaservice\wmfengine.dll"))) {
  Write-Host "Using cached Qt 5.15.19 at $QtInstallDir"
}
else {
  $QtSrcRoot = Join-Path $WorkRoot "qt5-src"
  $QtBuildRoot = Join-Path $WorkRoot "qt5-build"
  New-Item -ItemType Directory -Force -Path $QtSrcRoot, $QtBuildRoot | Out-Null

  $qtModules = @("qtbase", "qtdeclarative", "qtsvg", "qtimageformats", "qtmultimedia", "qtwinextras", "qttools", "qttranslations")
  foreach ($mod in $qtModules) {
    $modDir = Join-Path $QtSrcRoot $mod
    if (-not (Test-Path $modDir)) {
      Invoke-Checked "git" @("clone", "--depth", "1", "--branch", "v5.15.19-lts-lgpl", "https://github.com/qt/$mod.git", $modDir)
    }
  }

  # Patch qmake bootstrap Makefile.win32 so win32-clang-msvc compiles 32-bit x86 (/MT) and links with MSVC link.exe + kernel32.lib
  $qmakeWin32Mk = Join-Path $QtSrcRoot "qtbase\qmake\Makefile.win32"
  $qmakeMkText = Get-Content -Path $qmakeWin32Mk -Raw
  if ($qmakeMkText -notmatch 'WINXP_PRESCOTT_QMAKE') {
    $qmakeMkText = $qmakeMkText -replace '(?m)^CXX[ \t]*=[ \t]*clang-cl[ \t]*\r?$', "# WINXP_PRESCOTT_QMAKE`r`nCXX               = clang-cl -m32 /MT"
    $qmakeMkText = $qmakeMkText -replace '(?m)^LINKER[ \t]*=[ \t]*lld-link[ \t]*\r?$', "LINKER            = link"
    $qmakeMkText = $qmakeMkText -replace '(?m)^LFLAGS[ \t]*=[ \t]*\r?$', "LFLAGS            = /MACHINE:X86 /SUBSYSTEM:CONSOLE,5.01 /OSVERSION:5.01"
    $qmakeMkText = $qmakeMkText -replace '(?m)^LIBS[ \t]*=[ \t]*([^\r\n]+)\r?$', 'LIBS        = $1 kernel32.lib'
    Set-Content -Path $qmakeWin32Mk -Value $qmakeMkText -Encoding ASCII
  }

  # Customize win32-clang-msvc for x86 XP (5.01), /MT (VC-LTL5), link.exe, YY-Thunks DLL entry, and Prescott optimization.
  $clangMkspec = Join-Path $QtSrcRoot "qtbase\mkspecs\win32-clang-msvc\qmake.conf"
  $mkspecText = Get-Content -Path $clangMkspec -Raw
  if ($mkspecText -notmatch 'WINXP_PRESCOTT_PATCHED') {
    $xpPatchBlock = @"
# WINXP_PRESCOTT_PATCHED
QMAKE_CC                              = clang-cl -m32
QMAKE_CXX                             = `$`$QMAKE_CC
QMAKE_LINK                            = link
QMAKE_LIB                             = lib /NOLOGO
QMAKE_CFLAGS                         += /clang:-march=prescott /clang:-mtune=prescott /clang:-mfpmath=sse
QMAKE_CXXFLAGS                       += /clang:-march=prescott /clang:-mtune=prescott /clang:-mfpmath=sse
QMAKE_CFLAGS_RELEASE                  = `$`$QMAKE_CFLAGS_OPTIMIZE -MT
QMAKE_CFLAGS_RELEASE_WITH_DEBUGINFO   = `$`$QMAKE_CFLAGS_OPTIMIZE -Zi -MT
QMAKE_CXXFLAGS_RELEASE                = `$`$QMAKE_CFLAGS_RELEASE
QMAKE_CXXFLAGS_RELEASE_WITH_DEBUGINFO = `$`$QMAKE_CFLAGS_RELEASE_WITH_DEBUGINFO
QMAKE_LFLAGS                         += /MACHINE:X86 /OSVERSION:5.01
QMAKE_LFLAGS_CONSOLE                  = /SUBSYSTEM:CONSOLE,5.01
QMAKE_LFLAGS_WINDOWS                  = /SUBSYSTEM:WINDOWS,5.01
QMAKE_LFLAGS_DLL                      = /DLL $YYDllLinkFlags
QMAKE_LIBS                           += kernel32.lib
"@
    $mkspecText = $mkspecText.Replace('load(qt_config)', "$xpPatchBlock`r`nload(qt_config)")
    Set-Content -Path $clangMkspec -Value $mkspecText -Encoding ASCII
  }

  $qtBaseBuild = Join-Path $QtBuildRoot "qtbase"
  if (-not (Test-Path $QtCoreDll)) {
    New-Item -ItemType Directory -Force -Path $qtBaseBuild | Out-Null

    $prefixLib = (Join-Path $PrefixDir "lib") -replace '\\', '/'
    $prefixInc = (Join-Path $PrefixDir "include") -replace '\\', '/'

    $env:OPENSSL_LIBS = "-L$prefixLib -llibssl -llibcrypto -lws2_32 -lgdi32 -ladvapi32 -lcrypt32 -luser32"

    $configureBat = Join-Path $QtSrcRoot "qtbase\configure.bat"
    Invoke-Checked "cmd.exe" @(
      "/c", $configureBat,
      "-prefix", $QtInstallDir,
      "-opensource", "-confirm-license",
      "-release", "-shared",
      "-platform", "win32-clang-msvc",
      "-make-tool", $qtMakeTool,
      "-opengl", "desktop", "-no-angle",
      "-sse2", "-sse3", "-no-ssse3", "-no-sse4.1", "-no-sse4.2", "-no-avx", "-no-avx2", "-no-avx512",
      "-system-zlib",
      "-openssl-linked",
      "-I", $prefixInc,
      "-L", $prefixLib,
      "-no-iconv", "-no-dbus", "-no-fontconfig", "-no-freetype",
      "-qt-harfbuzz", "-qt-doubleconversion", "-qt-pcre",
      "-no-dtls", "-no-ocsp", "-no-sctp", "-no-system-proxies",
      "-no-feature-jalalicalendar", "-no-feature-hijricalendar", "-no-feature-islamiccivilcalendar",
      "-nomake", "examples", "-nomake", "tests"
    ) $qtBaseBuild

    Invoke-Checked $qtMakeTool @() $qtBaseBuild
    Invoke-Checked "nmake" @("install") $qtBaseBuild
  }

  $qmakeExe = Join-Path $QtInstallDir "bin\qmake.exe"
  foreach ($mod in @("qtdeclarative", "qtsvg", "qtimageformats", "qtmultimedia", "qtwinextras", "qttools", "qttranslations")) {
    $modBuild = Join-Path $QtBuildRoot $mod
    New-Item -ItemType Directory -Force -Path $modBuild | Out-Null
    $qmakeArgs = @((Join-Path $QtSrcRoot $mod))
    if ($mod -eq "qtmultimedia") {
      # Disable Vista+ Media Foundation (wmf) and Enhanced Video Renderer (evr) so dsengine uses XP-native DirectShow + VMR9.
      $qmakeArgs += @("--", "-no-evr", "-no-wmf")
    }
    Invoke-Checked $qmakeExe $qmakeArgs $modBuild
    Invoke-Checked $qtMakeTool @() $modBuild
    Invoke-Checked "nmake" @("install") $modBuild
  }

  # Build qsqlmysql plugin against our XP+Prescott libmariadb
  if (-not (Test-Path $QSqlMysqlDll)) {
    $mysqlBuild = Join-Path $QtBuildRoot "qsqlmysql"
    New-Item -ItemType Directory -Force -Path $mysqlBuild | Out-Null
    $mariaInc = if (Test-Path (Join-Path $PrefixDir "include\mariadb\mysql.h")) {
      Join-Path $PrefixDir "include\mariadb"
    } else {
      Join-Path $PrefixDir "include"
    }
    $mariaLib = if (Test-Path (Join-Path $PrefixDir "lib\mariadb\libmariadb.lib")) {
      Join-Path $PrefixDir "lib\mariadb"
    } else {
      Join-Path $PrefixDir "lib"
    }
    Invoke-Checked $qmakeExe @(
      (Join-Path $QtSrcRoot "qtbase\src\plugins\sqldrivers"),
      "--",
      "MYSQL_INCDIR=$mariaInc",
      "MYSQL_LIBDIR=$mariaLib",
      "MYSQL_LIBS=-llibmariadb"
    ) $mysqlBuild
    Invoke-Checked $qtMakeTool @("sub-mysql") $mysqlBuild
    Invoke-Checked "nmake" @("sub-mysql-install_subtargets") $mysqlBuild
  }

  # Fix hardcoded -L paths inside .prl files just like qt-minimalistic-builds
  Get-ChildItem -Path (Join-Path $QtInstallDir "lib") -Filter "*.prl" -Recurse | ForEach-Object {
    $txt = Get-Content $_.FullName -Raw
    $fixed = $txt -replace '-L[^ ]* ', '-L$$[QT_INSTALL_LIBS]/ '
    if ($fixed -ne $txt) {
      Set-Content -Path $_.FullName -Value $fixed -Encoding ASCII
    }
  }
}

if ($BuildQtOnly) {
  Write-Host "BuildQtOnly specified; stopping after Stage 5."
  exit 0
}

# ---------------------------------------------------------------------------
# Stage 6: Patch Go SDK for Windows XP (386 + GO386=sse2) & ensure Go vendor
# ---------------------------------------------------------------------------
Write-Host "=== Stage 6: Preparing Windows XP Go SDK ==="
$goOrig = (Get-Command go -ErrorAction Stop).Source
$goOrigRoot = (& $goOrig env GOROOT).Trim()
$GoXpRoot = Join-Path $WorkRoot "go-xp"
$GoXpStamp = Join-Path $GoXpRoot ".xp-patched-v1"
if (-not (Test-Path $GoXpStamp)) {
  if (Test-Path $GoXpRoot) {
    Remove-Item -Path $GoXpRoot -Recurse -Force
  }
  Write-Host "Copying Go SDK from $goOrigRoot to $GoXpRoot..."
  Copy-Item -Path $goOrigRoot -Destination $GoXpRoot -Recurse -Force
  Invoke-Checked "python" @((Join-Path $PSScriptRoot "patch-go-winxp.py"), $GoXpRoot)
  $env:GOROOT = $GoXpRoot
  $env:CGO_ENABLED = "0"
  Write-Host "Rebuilding patched Go linker (cmd/link) for PE 5.01..."
  Invoke-Checked (Join-Path $GoXpRoot "bin\go.exe") @("install", "cmd/link")
  Set-Content -Path $GoXpStamp -Value "ok" -Encoding ASCII
}

$env:GOROOT = $GoXpRoot
$env:PATH = "$(Join-Path $GoXpRoot 'bin');$env:PATH"
$env:GOOS = "windows"
$env:GOARCH = "386"
$env:GO386 = "sse2"
$env:CGO_ENABLED = "0"

$ArticleExtractorDir = Join-Path $RepoRoot "resources\scripts\standalone\article-extractor"
if (-not (Test-Path (Join-Path $ArticleExtractorDir "vendor\modules.txt"))) {
  Write-Host "Vendoring article-extractor Go dependencies..."
  Invoke-Checked (Join-Path $GoXpRoot "bin\go.exe") @("mod", "vendor") $ArticleExtractorDir
}

# ---------------------------------------------------------------------------
# Stage 7: Configure, Build, and Install RSS Guard (WinXP + Prescott)
# ---------------------------------------------------------------------------
Write-Host "=== Stage 7: Building RSS Guard ==="
$RssBuild = Join-Path $WorkRoot "rssguard-build"
$AppStageDir = Join-Path $RssBuild "app"
if (Test-Path $AppStageDir) {
  Remove-Item -Path $AppStageDir -Recurse -Force
}

$GoXpExe = Join-Path $GoXpRoot "bin\go.exe"
$env:PATH = "$(Join-Path $QtInstallDir 'bin');$(Join-Path $PrefixDir 'bin');$env:PATH"

Invoke-Checked "cmake" @(
  "-G", "Ninja",
  "-S", $RepoRoot,
  "-B", $RssBuild,
  "-DCMAKE_TOOLCHAIN_FILE=$ToolchainFile",
  "-DCMAKE_BUILD_TYPE=RelWithDebInfo",
  "-DCMAKE_INSTALL_PREFIX=$AppStageDir",
  "-DCMAKE_PREFIX_PATH=$QtInstallDir;$PrefixDir",
  "-DZLIB_ROOT=$PrefixDir",
  "-DGO_EXECUTABLE=$GoXpExe",
  "-DBUILD_WITH_QT6=OFF",
  "-DWEB_ARTICLE_VIEWER_WEBENGINE=OFF",
  "-DENABLE_COMPRESSED_SITEMAP=ON",
  "-DENABLE_MEDIAPLAYER_LIBMPV=OFF",
  "-DENABLE_MEDIAPLAYER_QTMULTIMEDIA=ON",
  "-DBUILD_XMPP_PLUGIN=OFF",
  "-DENABLE_ICU=OFF",
  "-DUPDATE_TRANSLATIONS=OFF",
  "-DBUILD_TESTS=OFF"
)
Invoke-Checked "cmake" @("--build", $RssBuild, "--parallel")
Invoke-Checked "cmake" @("--install", $RssBuild)

# ---------------------------------------------------------------------------
# Stage 8: Stage Runtime Dependencies & Verify XP PE / API Compatibility
# ---------------------------------------------------------------------------
Write-Host "=== Stage 8: Staging runtime DLLs & verifying PE headers ==="

# Remove x64 prebundled MSVC140/clang-format binaries copied by upstream install rules
Get-ChildItem -Path $AppStageDir -Filter "*.dll" | Where-Object {
  $_.Name -match '^(msvcp140|vcruntime140|concrt140|vcomp140|api-ms-win-)'
} | Remove-Item -Force
$x64ClangFmt = Join-Path $AppStageDir "clang-format.exe"
if (Test-Path $x64ClangFmt) {
  Remove-Item $x64ClangFmt -Force
}

$windeployqt = Join-Path $QtInstallDir "bin\windeployqt.exe"
Invoke-Checked $windeployqt @(
  "--verbose", "1",
  "--no-compiler-runtime",
  "--no-system-d3d-compiler",
  "--no-opengl-sw",
  "--no-webkit2",
  "--no-quick-import",
  "--release",
  "--dir", $AppStageDir,
  (Join-Path $AppStageDir "rssguard.exe"),
  (Join-Path $AppStageDir "rssguard.dll"),
  (Join-Path $AppStageDir "plugins")
)

# Remove unneeded SQL drivers if windeployqt deployed them
Remove-Item (Join-Path $AppStageDir "sqldrivers\qsqlodbc.dll") -ErrorAction SilentlyContinue
Remove-Item (Join-Path $AppStageDir "sqldrivers\qsqlpsql.dll") -ErrorAction SilentlyContinue

# Deploy runtime DLLs for zlib, OpenSSL 3, MariaDB Connector/C, and qsqlmysql
$zlibDll = Get-ChildItem -Path (Join-Path $PrefixDir "bin") -Filter "zlib*.dll" | Select-Object -First 1
if (-not $zlibDll) {
  throw "zlib DLL not found under $(Join-Path $PrefixDir 'bin')"
}
Copy-Item $zlibDll.FullName $AppStageDir -Force
Copy-Item (Join-Path $PrefixDir "bin\libcrypto-3.dll") $AppStageDir -Force
Copy-Item (Join-Path $PrefixDir "bin\libssl-3.dll") $AppStageDir -Force

$mariaDll = Get-ChildItem -Path $PrefixDir -Filter "libmariadb.dll" -Recurse | Select-Object -First 1
if (-not $mariaDll) {
  throw "libmariadb.dll not found under $PrefixDir"
}
Copy-Item $mariaDll.FullName $AppStageDir -Force

$sqlDriversDir = Join-Path $AppStageDir "sqldrivers"
New-Item -ItemType Directory -Force -Path $sqlDriversDir | Out-Null
Copy-Item $QSqlMysqlDll $sqlDriversDir -Force

# Remove non-XP or unneeded Direct3D/ANGLE DLLs if windeployqt pulled any
Get-ChildItem -Path $AppStageDir -Filter "d3dcompiler_*.dll" | Remove-Item -Force

# Verify every single .exe and .dll in AppStageDir!
Invoke-Checked "python" @((Join-Path $PSScriptRoot "verify-xp-binaries.py"), $AppStageDir)

# ---------------------------------------------------------------------------
# Stage 9: Package (.7z portable + NSIS .exe installer)
# ---------------------------------------------------------------------------
Write-Host "=== Stage 9: Packaging portable .7z and NSIS installer ==="
$gitRev = (git -C $RepoRoot rev-parse --short HEAD).Trim()
$isDev = $env:GITHUB_REF -notmatch '^refs/tags/[0-9]'
if ($isDev) {
  $pkgBase = "rssguard-dev-$gitRev-text-qt5-winxp-prescott"
} else {
  $gitTag = (git -C $RepoRoot describe --tags (git -C $RepoRoot rev-list --tags --max-count=1)).Trim()
  $pkgBase = "rssguard-$gitTag-text-qt5-winxp-prescott"
}

$prepareInstaller = Join-Path $RepoRoot "resources\scripts\github-actions\prepare-windows-installer.py"
$7za = Join-Path $RepoRoot "resources\scripts\7za\7za.exe"
$nsis = Join-Path $RepoRoot "resources\scripts\nsis\makensis.exe"

Invoke-Checked "python" @(
  $prepareInstaller,
  "--stage", (Join-Path $RssBuild "app"),
  "--definitions", (Join-Path $RssBuild "NSIS.definitions.nsh"),
  "--output", (Join-Path $RssBuild "NSIS.payload.nsh")
)

Invoke-Checked $7za @("a", "-t7z", "-mmt", "-mx9", (Join-Path $RssBuild "$pkgBase.7z"), (Join-Path $RssBuild "app\*"))
Invoke-Checked $nsis @("/NOCONFIG", "/WX", "/XOutFile $pkgBase.exe", "NSIS.template.in") $RssBuild

Write-Host "=== Build completed successfully! Artifacts in $RssBuild ==="
Get-ChildItem -Path $RssBuild -Include "$pkgBase.7z", "$pkgBase.exe" -File | Format-Table Name, Length
