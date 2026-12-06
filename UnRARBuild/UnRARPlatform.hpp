#pragma once
// Upstream selects pointer-cast unaligned loads on aarch64. Although supported
// by the hardware, those casts violate C++ alignment rules and trigger UBSan.
// Select upstream's existing portable byte-access path before rar.hpp loads
// rawint.hpp. Clang can still optimize the defined byte operations into loads.
// No third-party source or decompression algorithm is modified.
#include "raros.hpp"
#include "rartypes.hpp"
#include "os.hpp"
#undef ALLOW_MISALIGNED
