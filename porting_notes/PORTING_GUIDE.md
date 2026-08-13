# FreeArc Porting & Modernization Guide (GCC 13+ / C++14+ Compatibility)

This comprehensive guide serves as an exhaustive reference for porting the legacy **FreeArc** codebase (including the `Unarc` extraction tool, compression library, and cryptographic modules) to modern 64-bit Unix/Linux systems (e.g., Ubuntu 24.04+, Debian 12+) using contemporary compilers (GCC 13/14+). 

By following the systematic resolutions below, you can repeat the porting process on a completely fresh legacy FreeArc codebase with ease.

---

## 1. Build System Modernization

### Legacy State & Issues:
*   The legacy codebase relies on a deeply nested hierarchy of platform-specific makefiles (`makefile`, `unix-common.mak`, `win32-common.mak`).
*   These legacy scripts hardcode obsolete 32-bit x86 target flags (e.g., `-march=i486 -mtune=pentiumpro`) which fail constraint checks or fail to compile on 64-bit modern architectures.
*   Header directories are specified via fragile relative paths that break when files are built out-of-tree.

### Modern Solution:
Abandon the legacy makefile hierarchy and implement a unified, root-level `CMakeLists.txt`. 

**Key Configuration Template:**
```cmake
cmake_minimum_required(VERSION 3.15)
project(FreeArc C CXX)

set(CMAKE_CXX_STANDARD 14)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# Enforce essential modern compiler definitions
add_definitions(
    -DFREEARC_UNIX
    -D_FILE_OFFSET_BITS=64
    -DLTC_NO_ASM
    -D_GNU_SOURCE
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
    Compression/CompressionLibrary.cpp
    # Add other core source units...
)
```

---

## 2. Insecure & Removed APIs (`gets`)

### Legacy State & Issues:
*   Legacy CLI interactive input code in `Unarc/CUI.h` captures passwords and overwrite decisions using the `gets()` standard library function:
    ```cpp
    char answer[256]; gets (answer);
    ```
*   **The Error:** `gets()` does not perform bounds checking and is highly susceptible to buffer overflows. It was deprecated in C++11 and **completely removed** from standard headers in C++14. Modern compilers (GCC 13+) fail compilation with a hard error when `gets()` is invoked.

### Modern Solution:
Refactor all calls of `gets()` to use the safe, bounded standard `fgets()` function.
```cpp
// In Unarc/CUI.h
char answer[256];
if (fgets(answer, sizeof(answer), stdin) != NULL) {
    // Remove the trailing newline if present
    size_t len = strlen(answer);
    if (len > 0 && answer[len - 1] == '\n') {
        answer[len - 1] = '\0';
    }
}
```

---

## 3. Inline Assembly & Architecture Mismatch (libtomcrypt)

### Legacy State & Issues:
*   The legacy embedded cryptographic engine (`libtomcrypt` inside `Compression/_Encryption/`) compiles with platform-specific inline assembly macros optimized for 32-bit x86.
*   **The Error:** On 64-bit compilers (x86_64, ARM, etc.), legacy x86-32 instructions (such as `rorl` constraints in `tomcrypt_macros.h`) fail compiler constraints, generating the following error:
    ```
    error: impossible constraint in 'asm'
    ```

### Modern Solution:
1.  **Global Compiler Def:** Pass the compiler definition `-DLTC_NO_ASM` (or `#define LTC_NO_ASM`) globally to the compiler.
2.  **Impact:** This bypasses the inline assembly implementations in `tomcrypt_macros.h` entirely, forcing LibTomCrypt to fall back on generic, pure C bitwise shifts (`<<` and `>>`).
3.  **Modern Advantage:** Modern GCC compilers automatically vectorize and optimize these shift operations, yielding performance comparable to or exceeding hand-written assembly on modern CPU extensions.

---

## 4. Single-Translation-Unit Duplications & Linker Errors

### Legacy State & Issues:
*   FreeArc's encryption wrapper `Compression/_Encryption/C_Encryption.cpp` implements inline include mapping:
    ```cpp
    #include "ciphers/blowfish.c"
    #include "ciphers/aes.c"
    #include "hashes/sha512.c"
    ```
*   **The Error:** If the build system attempts to compile `aes.c`, `blowfish.c`, or any of the other referenced `.c` files as standalone source objects while *also* compiling `C_Encryption.cpp`, the linker will fail with a massive wall of `multiple definition of ...` errors during the final linkage stage.

### Modern Solution:
*   **Strict Source Exclusion:** Do **not** compile the nested `.c` files in your source files list.
*   Treat them strictly as header-like implementations. Only compile the parent wrapper `C_Encryption.cpp`. All nested cipher/hash implementations will be included inline correctly within that single translation unit.

---

## 5. Missing / Incomplete Header Guards & Unresolved Configurations

### Legacy State & Issues:
*   **`aes_tab.c` Resolution Error:** Some lookup tables in the encryption layer (like `aes_tab.c`) are compiled directly but lack references to the master types, causing compiler errors about missing standard type names like `ulong32`.
*   **Missing Files in Distribution:** The default configuration file `tomcrypt_custom.h` enables several specific cipher tables and algorithms whose source files were removed from the FreeArc distribution (such as `twofish_tab.c` and `sha384.c`), resulting in unresolved symbol linker errors.

### Modern Solution:
1.  **Inject Master Headers:** Prepend `#include "tomcrypt.h"` to `aes_tab.c` so the cryptographic type mappings are resolved prior to parsing the table array structures.
2.  **Strip Undefined Algorithms:** In `tomcrypt_custom.h`, comment out definitions for algorithms whose sources are not present in the workspace, ensuring the ciphers fall back to computing lookup states dynamically at initialization:
    ```cpp
    /* #define LTC_TWOFISH_TABLES */
    /* #define LTC_SHA384 */
    ```

---

## 6. Stricter Modern C++ Compiler Compliance (Headers & Scopes)

### Legacy State & Issues:
*   Legacy codebase frequently relies on "implicit includes" where standard headers like `<cstdio>`, `<cstdlib>`, `<cstring>`, `<climits>`, and `<ctime>` were indirectly pulled in via other headers.
*   **The Error:** GCC 13+ enforces strict header hygiene. If a file uses `printf`, `malloc`, `memset`, `INT_MAX`, or `time_t`, it must explicitly include its corresponding standard library header.

### Modern Solution:
Perform a surgical pass across the codebase and explicitly include missing standard system headers where functions are reported as undefined:
```cpp
#include <cstdio>  // For printf, sprintf, FILE, fgets
#include <cstdlib> // For malloc, free, realloc, exit
#include <cstring> // For memcpy, strcpy, strcmp, memset
#include <climits> // For INT_MAX, UINT_MAX
#include <ctime>   // For time_t, time
```

---

## 7. Crucial Security & Structural Deficiencies to Mitigate

During any porting effort, you **must** patch several critical security flaws that reside in the legacy unarchiving logic. Modern platforms are highly sensitive to these memory safety violations, which can lead to application crashes or malicious exploits.

### A. Memory Allocation Integer Overflows (64-to-32-bit Truncation)
*   **The Issue:** In `Unarc/ArcStructure.h`, the `MEMORY_BUFFER::open` and `openCompressedCheckCRC` classes accept a 64-bit untrusted block size (`origsize` or `size`) from the archive footer and perform:
    ```cpp
    buf = (char*) malloc (size + 8);
    ```
    On 32-bit platforms, or when compiled under systems where `size_t` truncates the allocation size, the addition of `8` can cause integer wrapping, resulting in a tiny allocation followed by a huge out-of-bounds heap write.
*   **Resolution:** Implement strict validation checks to prevent arithmetic wraps and limit the maximum allowed in-memory structural block allocation:
    ```cpp
    if (size > (size_t)-9 || size > 512 * 1024 * 1024) { // limit headers to 512MB
        throw std::bad_alloc();
    }
    ```

### B. Unchecked Array Allocations (`new T[n]`)
*   **The Issue:** The `DIRECTORY_BLOCK` decoder uses `MEMORY_BUFFER::read(int n, ARRAY<T> *array)` to deserialize arrays of files, sizes, and timestamps, calling `new T[n]` using an attacker-controlled file count `n`. If `n * sizeof(T)` overflows, a tiny buffer is allocated but the decoder still executes a long loop writing entries out of bounds.
*   **Resolution:** Verify that the item count `n` does not exceed the absolute physical bounds of the remaining raw header buffer size. An array cannot contain more structures than there are remaining serialized bytes in the stream.

### C. Unchecked String Buffers
*   **The Issue:** `MEMORY_BUFFER::read(char* *x)` maps strings directly into the memory-mapped heap block using standard null-byte termination checks. If the buffer runs out before a null byte is found, pointers advance past allocated memory.
*   **Resolution:** Always bounds-check pointers against `bufend` prior to or during null-character mapping operations.
