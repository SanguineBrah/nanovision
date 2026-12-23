// Forced into every source (CMakeLists.txt: -include): nothing reads the debug console, so printf / puts
// calls vanish at compile time together with their string literals (the linker keeps merged strings
// even when their only user is garbage-collected).
#pragma once
#ifndef __ASSEMBLER__
#include <stdio.h>
#define printf(...) (0)
#define puts(s) (0)
#endif
