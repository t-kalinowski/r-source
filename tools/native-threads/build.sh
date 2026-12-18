#!/usr/bin/env bash
# Run from the repository root with Docker set to Linux containers.
set -euo pipefail
version=${1:?usage: build.sh VERSION OUTPUT_DIR}
output=${2:?missing output directory}
image=r-threads:$version
docker build -f tools/native-threads/Dockerfile --build-arg "VERSION=$version" --output "$output" .
docker build -f tools/native-threads/runtime.Dockerfile -t "$image" "$output"
arch=$(docker image inspect --format '{{.Architecture}}' "$image")
name=r-threads-$version-$arch
docker run --rm -i "$image" Rscript --vanilla - < tests/native-thread/distribution.R
docker run --rm -i "$image" < tests/native-thread/distribution.R
mv "$output/r-threads.deb" "$output/$name.deb"
docker save "$image" | gzip > "$output/$name.tar.gz"
docker load -i "$output/$name.tar.gz"
docker run --rm -i "$image" Rscript --vanilla - < tests/native-thread/startup.R
docker run --rm -i "$image" Rscript --vanilla -e \
    'options(threads.direct = FALSE); source(file("stdin"))' < tests/native-thread/thread-core.R
