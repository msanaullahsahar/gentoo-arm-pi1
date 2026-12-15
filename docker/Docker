FROM ubuntu:24.04
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates curl wget git xz-utils bzip2 gzip tar coreutils findutils \
    util-linux binutils fdisk dosfstools e2fsprogs parted kmod openssl python3 \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /work
ENTRYPOINT ["/bin/bash"]
