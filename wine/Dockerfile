# Builds Wine, FEX and DXMT for the iPhone without a Mac. Sources, the iPhone SDK and all output live in the mounted folder, not in the image.
FROM debian:trixie-slim
RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates curl git make cmake ninja-build meson pkg-config python3 python3-setuptools python3-mako perl xz-utils zip unzip \
      flex bison gettext autoconf automake libtool m4 file rsync xxd gcc g++ libc6-dev clang-19 lld-19 llvm-19 glslang-tools \
    && rm -rf /var/lib/apt/lists/*
ARG MINGW=20260421
RUN curl -fsSL https://github.com/mstorsjo/llvm-mingw/releases/download/$MINGW/llvm-mingw-$MINGW-ucrt-ubuntu-22.04-x86_64.tar.xz | tar -xJ -C /opt \
    && mv /opt/llvm-mingw-* /opt/llvm-mingw
COPY xcrun /usr/local/bin/xcrun
RUN chmod +x /usr/local/bin/xcrun && ln -s /usr/bin/llvm-lipo-19 /usr/local/bin/lipo && ln -s /usr/bin/llvm-objcopy-19 /usr/local/bin/llvm-objcopy && ln -s xcrun /usr/local/bin/libtool && ln -s /usr/bin/llvm-ar-19 /usr/local/bin/ar && ln -s /usr/bin/llvm-ranlib-19 /usr/local/bin/ranlib \
    && mkdir -p /opt/iphone/bin && for t in clang clang++ ar ranlib nm strip objcopy lipo otool libtool install_name_tool; do ln -s /usr/local/bin/xcrun /opt/iphone/bin/$t; done \
    && printf '#!/bin/sh\nnproc\n' > /usr/local/bin/sysctl && chmod +x /usr/local/bin/sysctl
RUN apt-get update && apt-get install -y --no-install-recommends patch python3-yaml python3-packaging && rm -rf /var/lib/apt/lists/*
# For KosmicKrisp: it makes parts of itself from OpenCL with tools that run here, and wants a newer Meson
RUN apt-get update && apt-get install -y --no-install-recommends llvm-19-dev libclang-19-dev libclang-cpp19-dev libllvmspirvlib-19-dev spirv-tools spirv-headers \
      libclc-19 libclc-19-dev libdrm-dev zlib1g-dev libzstd-dev python3-venv && rm -rf /var/lib/apt/lists/* \
    && python3 -m venv /opt/meson && /opt/meson/bin/pip install -q meson==1.13.1 mako==1.4.3 pyyaml==6.0.5 packaging==26.4
ENV PATH=/usr/local/bin:/opt/llvm-mingw/bin:/usr/sbin:/usr/bin:/sbin:/bin IPHONE_SDK=/work/sdk
WORKDIR /work
