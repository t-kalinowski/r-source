FROM ubuntu:24.04
RUN --mount=type=bind,source=r-threads.deb,target=/tmp/r-threads.deb \
    apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y \
        --no-install-recommends /tmp/r-threads.deb && rm -rf /var/lib/apt/lists/*
ENV PATH="/opt/R/4.6.2-threads/bin:${PATH}" LANG=C.UTF-8
USER ubuntu
WORKDIR /home/ubuntu
CMD ["R", "--vanilla"]
