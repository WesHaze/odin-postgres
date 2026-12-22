# Isolated compiler, libpq and PostgreSQL for both comparison harnesses.
FROM postgres:19@sha256:a3b48114862b375a73475637947e96ac529f8833eb805f85e9b3c7257e5f03e8
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends clang \
    && ln -s /lib/x86_64-linux-gnu/libpq.so.5 /usr/lib/x86_64-linux-gnu/libpq.so
COPY odin.tar.gz /tmp/odin.tar.gz
RUN echo '93e7767ee948ca8d1f88a4bc79585fe6913cd1fbab45a820df0beefd487db094  /tmp/odin.tar.gz' | sha256sum -c - \
    && mkdir /odin && tar -xzf /tmp/odin.tar.gz -C /odin --strip-components=1
