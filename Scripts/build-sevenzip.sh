#!/bin/zsh
set -euo pipefail

source_dir="${SRCROOT}/ThirdParty/7zip/CPP/7zip/Bundles/Format7zExtract"
library="${BUILT_PRODUCTS_DIR}/libSevenZipCore.a"
sanitizer_flags=""
sanitizer_suffix=""
if [[ "${ENABLE_ADDRESS_SANITIZER:-NO}" == "YES" ]]; then
    sanitizer_flags="${sanitizer_flags} -fsanitize=address"
    sanitizer_suffix="${sanitizer_suffix}-asan"
fi
if [[ "${ENABLE_UNDEFINED_BEHAVIOR_SANITIZER:-NO}" == "YES" ]]; then
    sanitizer_flags="${sanitizer_flags} -fsanitize=undefined"
    sanitizer_suffix="${sanitizer_suffix}-ubsan"
fi
if [[ -n "${sanitizer_flags}" ]]; then
    sanitizer_flags="${sanitizer_flags} -fno-omit-frame-pointer"
fi
object_dir="${TARGET_TEMP_DIR}/SevenZipCore-objects${sanitizer_suffix}"
mkdir -p "${object_dir}" "${BUILT_PRODUCTS_DIR}"
# Xcode can reuse one products directory after toggling sanitizers. Rebuild the
# archive from the matching object set so that no prior mode is linked by mistake.
rm -f "${library}"
cd "${source_dir}"
make -f ../../../../../../Integration/SevenZipCore.mk archiveviewer \
    "O=${object_dir}" "OUT_LIB=${library}" "SANITIZER_FLAGS=${sanitizer_flags}" -j 8
