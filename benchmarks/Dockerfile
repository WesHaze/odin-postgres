# Isolated compiler, libpq and PostgreSQL for both comparison harnesses.
FROM postgres:19@sha256:a3b48114862b375a73475637947e96ac529f8833eb805f85e9b3c7257e5f03e8
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends clang \
    && ln -s /lib/x86_64-linux-gnu/libpq.so.5 /usr/lib/x86_64-linux-gnu/libpq.so
COPY odin.tar.gz /tmp/odin.tar.gz
RUN echo '9fcb6689b821d2be783751fb8ba5b2e638546ef0631e17dabe85abab605df05e  /tmp/odin.tar.gz' | sha256sum -c - \
    && mkdir /odin && tar -xzf /tmp/odin.tar.gz -C /odin --strip-components=1
