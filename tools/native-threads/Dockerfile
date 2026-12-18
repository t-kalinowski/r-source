FROM ubuntu:24.04 AS build
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    build-essential gfortran libbz2-dev libcairo2-dev libcurl4-openssl-dev \
    libdeflate-dev libicu-dev libjpeg-dev liblzma-dev libpango1.0-dev libpcre2-dev \
    libpng-dev libreadline-dev libtiff-dev libtirpc-dev libxt-dev libzstd-dev \
    pkg-config tcl-dev texinfo tk-dev zlib1g-dev

# The Git mirror omits recommended package sources and built vignettes.
# Use the matching CRAN release for those files only.
ADD --checksum=sha256:c297040f6392b1dac6e5c0eb398422cfdaedf540ae2205edb9ad0d10cb10ee00 \
    https://cran.r-project.org/src/base/R-4/R-4.6.2.tar.gz /tmp/R.tar.gz
RUN mkdir /source && tar xzf /tmp/R.tar.gz -C /source --strip-components=1 --wildcards \
    'R-4.6.2/src/library/Recommended/*.tar.gz' 'R-4.6.2/src/library/Recommended/*.tgz'
COPY . /source
WORKDIR /build
RUN /source/configure --prefix=/opt/R/4.6.2-threads --enable-R-shlib \
        --enable-memory-profiling --with-x --with-tcltk --disable-java && \
    make -j"$(nproc)" && make install-strip DESTDIR=/package

# Index the prebuilt PDFs with the checkout's vignette sources and R code.
RUN cd /package/opt/R/4.6.2-threads/lib/R/library && \
    tar xzf /tmp/R.tar.gz --strip-components=3 --transform='s,/inst/doc/,/doc/,' \
        --wildcards 'R-4.6.2/src/library/*/inst/doc/*.pdf' && \
    /build/bin/Rscript --vanilla -e 'for (pkg in c("grid", "parallel", "stats", "utils")) tools:::.install_package_vignettes2(file.path("/source/src/library", pkg), pkg, tangle = TRUE)'

ARG VERSION
ARG TARGETARCH
RUN mkdir /package/DEBIAN && \
    sed -e "s/@ARCH@/$TARGETARCH/" -e "s/@VERSION@/$VERSION/" \
        /source/tools/native-threads/control > /package/DEBIAN/control && \
    dpkg-deb --build --root-owner-group /package /r-threads.deb

FROM scratch
COPY --from=build /r-threads.deb /
