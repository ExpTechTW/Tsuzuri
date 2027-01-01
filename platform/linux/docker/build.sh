#!/bin/sh
# Runs inside the dev container (docker/Dockerfile): engine tests, then the addon build, its tests and
# the .deb. The repository is mounted at /src; build output stays in the container's volumes, not the repo.
set -eu
cd /src
export CARGO_TARGET_DIR=/build/cargo
cargo test --release
cmake -S platform/linux -B /build/addon -DCMAKE_BUILD_TYPE=Release -DTSUZURI_CARGO_TARGET_DIR=/build/cargo
cmake --build /build/addon -j"$(nproc)"
ctest --test-dir /build/addon --output-on-failure
(cd /build/addon && rm -f ./*.deb && cpack -G DEB >/dev/null && ls -l /build/addon/*.deb)
# the package carries the model as a file, not a link to one
for deb in /build/addon/fcitx5-tsuzuri_*.deb; do
  dpkg-deb -c "$deb" | grep -q '^-.*/share/tsuzuri/model\.tsz$' || { echo "no model file in $deb" >&2; exit 1; }
done
