# Build and test environment for the fcitx5 addon. Ubuntu 24.04 is what the CI
# runner uses; Rust comes from rustup because the workspace needs edition 2024 (Rust 1.85+).
# x86_64 on an Apple Silicon host (colima --vz-rosetta): --platform linux/amd64 --build-arg BASE=amd64/ubuntu:24.04
ARG BASE=ubuntu:24.04
FROM ${BASE}
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
        build-essential cmake extra-cmake-modules pkg-config gettext file dpkg-dev \
        fcitx5 libfcitx5core-dev libfcitx5config-dev libfcitx5utils-dev fcitx5-modules-dev \
        curl ca-certificates \
    && rm -rf /var/lib/apt/lists/*
RUN curl -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain stable
ENV PATH=/root/.cargo/bin:$PATH
WORKDIR /src
