FROM alpine:3.25

ARG FTPSYNC_VERSION=20180513
ARG FTPSYNC_SHA256=f098ece22f2c8726e605bae2b6c4e1c81b9996e905e034ee937dc39a23459702

RUN apk add --no-cache bash rsync curl jq flock coreutils diffutils gawk ca-certificates

RUN wget -q -O /tmp/ftpsync.tar.gz "https://deb.debian.org/debian/project/ftpsync/ftpsync-current.tar.gz" \
    && echo "${FTPSYNC_SHA256}  /tmp/ftpsync.tar.gz" | sha256sum -c - \
    && mkdir -p /opt/ftpsync \
    && tar xzf /tmp/ftpsync.tar.gz -C /opt/ftpsync --strip-components=1 \
    && rm /tmp/ftpsync.tar.gz \
    && test -x /opt/ftpsync/bin/ftpsync \
    && grep -q "^VERSION=\"${FTPSYNC_VERSION}\"" /opt/ftpsync/bin/ftpsync

COPY --chmod=755 mirror-sync /usr/local/bin/mirror-sync

ENV HOME=/tmp LOGNAME=mirror
USER 1000:1000

ENTRYPOINT ["/usr/local/bin/mirror-sync"]
