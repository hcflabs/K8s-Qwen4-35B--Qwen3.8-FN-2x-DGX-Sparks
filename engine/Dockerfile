# syntax=docker/dockerfile:1
# Adapted from the KI-Gilde fork's production Dockerfile
# (github.com/KI-Gilde/infernix-dgx-spark), which they run on DGX Sparks.
# Multi-stage: CUDA 13.4 devel build -> runtime. scripts/build-image.sh fetches
# upstream at the pinned ref (scripts/image.env), applies engine/patches/*.patch
# (the three KI-Gilde production fixes), then builds with this file.
# Target: arm64 sm_121a (GB10). The runtime carries bash + awk for chart serve.sh.
FROM nvidia/cuda:13.4.2-devel-ubuntu26.04 AS build

ARG INFERNIX_CUDA_ARCH=121a
ENV INFERNIX_CUDA_ARCH=${INFERNIX_CUDA_ARCH}
ARG DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
    && apt-get install --yes --no-install-recommends \
        cmake \
        libavcodec-dev \
        libavformat-dev \
        libavutil-dev \
        libcurl4-openssl-dev \
        libjpeg-turbo8-dev \
        libswscale-dev \
        ninja-build \
        pkg-config \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /src
COPY . .
RUN cmake -S . -B /build -G Ninja \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_CUDA_ARCHITECTURES=${INFERNIX_CUDA_ARCH} \
        -DINFERNIX_BUILD_APPS=ON \
        -DBUILD_TESTING=OFF \
        -DINFERNIX_BUILD_BENCHMARKS=ON \
    && cmake --build /build --parallel --target infernix infernix-serve infernix_bench

FROM nvidia/cuda:13.4.2-runtime-ubuntu26.04
ARG DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
    && apt-get install --yes --no-install-recommends \
        ca-certificates \
        bash \
        mawk \
        coreutils \
        libavcodec62 \
        libavformat62 \
        libavutil60 \
        libcurl4t64 \
        libjpeg-turbo8 \
        libswscale9 \
    && rm -rf /var/lib/apt/lists/*

COPY --from=build /build/apps/infernix /usr/local/bin/infernix
COPY --from=build /build/apps/infernix-serve /usr/local/bin/infernix-serve
COPY --from=build /build/bench/infernix_bench /usr/local/bin/infernix_bench

WORKDIR /workspace
EXPOSE 8000
STOPSIGNAL SIGTERM
CMD ["infernix-serve", "--help"]