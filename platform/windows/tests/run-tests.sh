#!/bin/sh
# Builds and runs the platform-independent tests of the Windows front end with the host C++ compiler
# (macOS or Linux), and writes SVG previews of the candidate window to build/preview/.
set -eu
HERE=$(cd "$(dirname "$0")/.." && pwd)
OUT=$HERE/build/host
mkdir -p "$OUT" "$HERE/build/preview"
CXX=${CXX:-c++}
CORE="$HERE/src/core/keymap.cpp $HERE/src/core/composer.cpp $HERE/src/core/candidate_layout.cpp"
# shellcheck disable=SC2086
$CXX -std=c++17 -O1 -Wall -Wextra -Werror -o "$OUT/composer_test" "$HERE/tests/composer_test.cpp" $CORE
"$OUT/composer_test"
# shellcheck disable=SC2086
$CXX -std=c++17 -O1 -Wall -Wextra -Werror -o "$OUT/layout_preview" "$HERE/tests/layout_preview.cpp" $HERE/src/core/candidate_layout.cpp
"$OUT/layout_preview" "$HERE/build/preview"
