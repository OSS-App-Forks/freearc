cmake_minimum_required(VERSION 3.15)
project(FreeArc C CXX)

set(CMAKE_CXX_STANDARD 14)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# Enforce essential modern compiler definitions
add_compile_definitions(
    FREEARC_UNIX
    FREEARC_INTEL_BYTE_ORDER
    _FILE_OFFSET_BITS=64
    _LARGEFILE_SOURCE
    FREEARC_DECOMPRESS_ONLY
    _NO_EXCEPTIONS
    UNARC
    UNARC_DECRYPTION
    LTC_NO_ASM
    _GNU_SOURCE
)

# Modern compiler flags to suppress warning noise
add_compile_options(
    -Wall
    -Wno-unknown-pragmas
    -Wno-sign-compare
    -Wno-conversion
    -Wno-write-strings
)

# Header search paths
include_directories(
    .
    7zip/CPP/myWindows
    Compression
    Compression/_Encryption/headers
)

# Target: unarc
add_executable(unarc
    Unarc/unarc.cpp
    Environment.cpp
    Compression/CompressionLibrary.cpp
    Compression/Common.cpp
    Compression/External/C_External.cpp
    Compression/4x4/C_4x4.cpp
    Compression/DisPack/C_DisPack.cpp
    Compression/LZMA2/C_BCJ.cpp
    Compression/LZMA2/C_LZMA.cpp
    Compression/Dict/C_Dict.cpp
    Compression/Delta/C_Delta.cpp
    Compression/REP/C_REP.cpp
    Compression/LZP/C_LZP.cpp
    Compression/PPMD/C_PPMD.cpp
    Compression/MM/C_MM.cpp
    Compression/MM/C_TTA.cpp
    Compression/Tornado/C_Tornado.cpp
    Compression/GRZip/C_GRZip.cpp
    Compression/LZ4/C_LZ4.cpp
    Compression/_Encryption/C_Encryption.cpp
    Compression/CLS/C_CLS.cpp
)

# Link standard libraries
target_link_libraries(unarc
    pthread
    rt
)
