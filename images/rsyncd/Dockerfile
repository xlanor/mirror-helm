FROM alpine:3.25 AS build

ARG RSYNC_VERSION=3.5.2
ARG RSYNC_SHA256=a10d591825251e070f74c98df3daad195def4ed81b4a2de16169026aea33f6c8

RUN apk add --no-cache build-base perl zstd-dev zstd-static lz4-dev lz4-static

WORKDIR /src
RUN wget -q "https://download.samba.org/pub/rsync/src/rsync-${RSYNC_VERSION}.tar.gz" \
    && echo "${RSYNC_SHA256}  rsync-${RSYNC_VERSION}.tar.gz" | sha256sum -c - \
    && tar xzf "rsync-${RSYNC_VERSION}.tar.gz"

WORKDIR /src/rsync-${RSYNC_VERSION}
RUN ./configure \
        --disable-openssl \
        --disable-xxhash \
        --disable-acl-support \
        --disable-xattr-support \
        --disable-md2man \
        --disable-idn \
        --with-included-popt \
        --with-included-zlib \
        LDFLAGS="-static" \
    && make -j"$(nproc)" \
    && strip rsync \
    && ./rsync --version \
    && ! readelf -l rsync | grep -q "program interpreter"

RUN mkdir -p /rootfs/etc /rootfs/run/rsyncd /rootfs/tmp \
    && cp rsync /rootfs/rsync \
    && echo "nobody:x:65534:65534:nobody:/nonexistent:/sbin/nologin" > /rootfs/etc/passwd \
    && echo "nobody:x:65534:" > /rootfs/etc/group \
    && chown 65534:65534 /rootfs/run/rsyncd \
    && chmod 1777 /rootfs/tmp

FROM scratch

COPY --from=build /rootfs /

USER 65534:65534
EXPOSE 8873

ENTRYPOINT ["/rsync", "--daemon", "--no-detach", "--config=/etc/rsyncd/rsyncd.conf", "--log-file=/dev/stdout"]
