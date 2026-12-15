FROM ubuntu:20.04

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get -o Acquire::Retries=5 update -qq && \
    apt-get -o Acquire::Retries=5 install -y -qq \
      bc bison flex libssl-dev libelf-dev python3 make \
      gcc g++ build-essential gzip xz-utils ca-certificates \
      gcc-aarch64-linux-gnu binutils-aarch64-linux-gnu \
      clang-10 lld-10 llvm-10 libc6-dev-arm64-cross \
      rsync cpio kmod >/dev/null && \
    rm -rf /var/lib/apt/lists/*

WORKDIR /kernel
