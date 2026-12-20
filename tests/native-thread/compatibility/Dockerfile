ARG CANDIDATE=r-threads:0.1.3-pre.5e28d7be65
FROM $CANDIDATE
USER root
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    build-essential python3 gfortran libtbb-dev libblas3 liblapack3 libxt6t64 libtk8.6 \
    libgdal34t64 libgit2-1.7 libglpk40 libudunits2-0 libwebpmux3 libuv1t64 \
    libpangocairo-1.0-0 libdeflate0 fonts-dejavu-core pandoc git \
    && rm -rf /var/lib/apt/lists/*
USER ubuntu
ENV TZ=Etc/UTC LC_ALL=C.UTF-8 OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1
WORKDIR /work
