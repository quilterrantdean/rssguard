# CMake toolchain for Windows XP (x86 32-bit, subsystem 5.01)
# optimized for Intel Pentium 4 HT Prescott (SSE/SSE2/SSE3) using clang-cl + lld-link + VC-LTL5 + YY-Thunks.

set(CMAKE_SYSTEM_NAME Windows)
set(CMAKE_SYSTEM_VERSION 5.1)
set(CMAKE_SYSTEM_PROCESSOR x86)

set(CMAKE_C_COMPILER "clang-cl" CACHE FILEPATH "C compiler")
set(CMAKE_CXX_COMPILER "clang-cl" CACHE FILEPATH "C++ compiler")
set(CMAKE_LINKER "link" CACHE FILEPATH "Linker")
set(CMAKE_AR "lib" CACHE FILEPATH "Archiver")

# Override MSVC default subsystem flags so both GUI and console executables target Windows XP (5.01).
set(CMAKE_USER_MAKE_RULES_OVERRIDE "${CMAKE_CURRENT_LIST_DIR}/rules-override.cmake")
set(CMAKE_USER_MAKE_RULES_OVERRIDE_C "${CMAKE_CURRENT_LIST_DIR}/rules-override.cmake")
set(CMAKE_USER_MAKE_RULES_OVERRIDE_CXX "${CMAKE_CURRENT_LIST_DIR}/rules-override.cmake")

# Use static CRT (/MT) paired with VC-LTL5 (5.1.2600.0) so all binaries bind to Windows XP's msvcrt.dll
# and route STL/Win32 calls through YY-Thunks without shipping vcruntime140/msvcp140.
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded" CACHE STRING "MSVC runtime library")

set(_XP_PRESCOTT_ARCH_FLAGS "-m32 /clang:-march=prescott /clang:-mtune=prescott /clang:-mfpmath=sse")

set(CMAKE_C_FLAGS_INIT "${_XP_PRESCOTT_ARCH_FLAGS} /DWIN32 /D_WINDOWS /utf-8")
set(CMAKE_CXX_FLAGS_INIT "${_XP_PRESCOTT_ARCH_FLAGS} /DWIN32 /D_WINDOWS /EHsc /utf-8")

set(CMAKE_C_FLAGS_RELEASE_INIT "/O2 /Ob2 /DNDEBUG /MT")
set(CMAKE_CXX_FLAGS_RELEASE_INIT "/O2 /Ob2 /DNDEBUG /MT")
set(CMAKE_C_FLAGS_RELWITHDEBINFO_INIT "/O2 /Ob2 /Zi /DNDEBUG /MT")
set(CMAKE_CXX_FLAGS_RELWITHDEBINFO_INIT "/O2 /Ob2 /Zi /DNDEBUG /MT")

set(_XP_COMMON_LFLAGS "/MACHINE:X86 /OPT:REF /OPT:ICF /OSVERSION:5.01")
set(_XP_DLL_ENTRY_LFLAGS "/INCLUDE:_DllMainCRTStartupForYY_Thunks@12 /ENTRY:DllMainCRTStartupForYY_Thunks /ALTERNATENAME:_YY_ThunksOriginalDllMainCRTStartup@12=__DllMainCRTStartup@12")

set(CMAKE_EXE_LINKER_FLAGS_INIT "${_XP_COMMON_LFLAGS}")
set(CMAKE_SHARED_LINKER_FLAGS_INIT "${_XP_COMMON_LFLAGS} /SUBSYSTEM:WINDOWS,5.01 ${_XP_DLL_ENTRY_LFLAGS}")
set(CMAKE_MODULE_LINKER_FLAGS_INIT "${_XP_COMMON_LFLAGS} /SUBSYSTEM:WINDOWS,5.01 ${_XP_DLL_ENTRY_LFLAGS}")
