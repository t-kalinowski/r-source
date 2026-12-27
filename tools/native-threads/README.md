# Publishing the native threads prototype

The [workflow](../../.github/workflows/native-threads.yaml) builds native
Ubuntu 24.04 packages and Docker images on x86-64 and ARM64 runners.
Each image installs the exact package offered for download. The
[smoke test](../../tests/native-thread/distribution.R) runs through both
`R` and `Rscript`. It covers maps, futures, shared assignments, session
options and a worker waiting on its own child and continuation with
one slot available. The build then reloads the Docker archive, starts eight
workers and runs the [core evaluator tests](../../tests/native-thread/thread-core.R).

The site build reads the [example times](../../tests/native-thread/evidence/examples/README.md),
[matched stock comparison](../../tests/native-thread/evidence/2026-12-22-c6c8fefdf3/README.md)
and [package results](../../tests/native-thread/compatibility/README.md).
It reads the package expressions without evaluating them. Chromium checks
the sidebar, search, worker counts, both ways to run the simulation,
all four bootstrap sample sizes, session requests and times with shared
writes, the package selector, downloads and
[interactive diagrams](../../doc/native-threads-guide/README.md).
The browser test runs the copied examples and all four downloaded timing scripts
in the image. It checks the answers and output format. The displayed
times always come from the recorded measurements.

The Docker build takes the 15 recommended package sources and the
prebuilt base-package vignette PDFs from the
[R 4.6.2 tarball](https://cran.r-project.org/src/base/R-4/R-4.6.2.tar.gz)
after verifying its SHA-256 checksum. The interpreter and base packages
come from this checkout. The packaged R includes readline, Cairo, X11,
Tcl/Tk, memory profiling and the bundled BLAS and LAPACK. Graphical
windows require access to a display. Java support is disabled.
The backend needs Linux with glibc. The ARM64 image runs on Apple silicon
in Docker Desktop. Use the amd64 image on Windows x64 or an Intel Mac,
with Docker Desktop set to Linux containers. The R session in the
container needs Linux packages.

## Apple silicon

For a release, download the `arm64.tar.gz` image and use the commands on
[Installation page](https://t-kalinowski.github.io/r-source/install.html). To try this
checkout before publication, start Docker Desktop and run these commands
in Terminal from the repository root.

```sh
out=$(mktemp -d)
DOCKER_DEFAULT_PLATFORM=linux/arm64 bash tools/native-threads/build.sh 0.1.3 "$out"
docker run --rm -it r-threads:0.1.3
```

Docker builds R and runs the distribution checks. The image stays in
Docker and the two build files are in `$out`. The build uses the package
manager inside Ubuntu. It leaves your macOS R installation alone.

## First release

1. In the [fork](https://github.com/t-kalinowski/r-source), enable Actions.
   In Settings → Pages, select **GitHub Actions** as the source. If the
   `github-pages` environment restricts deployments, allow tags matching
   `native-threads-*`. The fork can keep `trunk` as its default branch.
2. Commit the changes on `native-threads-r-4.6.2` and push the branch.

   ```sh
   git push fork native-threads-r-4.6.2
   ```

   This runs the build with version `0.0.0` and saves the packages and
   images as temporary Actions artifacts. Review both jobs. Branch pushes
   leave existing releases and Pages alone.
3. Tag the tested commit and push the tag. For example, from the tested
   branch tip, run

   ```sh
   git tag native-threads-0.1.3
   git push fork refs/tags/native-threads-0.1.3
   ```

   Use a new `native-threads-X.Y.Z` tag for each release. Both builds
   must pass before the workflow publishes a **public prerelease** with
   four assets and `SHA256SUMS`. Pages then deploys with links to that tag.
4. Check the [homepage](https://t-kalinowski.github.io/r-source/) and
   download links before sending the [R-devel draft](r-devel.txt).
   The workflow leaves the announcement to you. If only Pages fails,
   fix its settings and rerun the failed job for the same tag.

## Local preview

To edit the site, run `quarto preview doc/native-threads-guide` from
the repository root with Quarto, Python 3.9 or newer and `Rscript`.
See the [website guide](../../doc/native-threads-guide/README.md)
for how the pages use the recorded measurements.

To check the release build on Ubuntu, use Docker, Quarto, Python 3.9 or
newer, Node.js, npm and Chrome. Choose an output directory outside the checkout.

```sh
out=$(mktemp -d)
tools/native-threads/build.sh 0.1.3 "$out/assets"
tools/native-threads/site.sh 0.1.3 "$out/site"
npm install --prefix "$out" --no-audit --no-fund playwright@1.62.1
export NODE_PATH="$out/node_modules"
export CHROME=$(command -v google-chrome)
node doc/native-threads-site/check.cjs "$out/site" 0.1.3
R_THREADS_SITE="$out/site" node doc/native-threads-guide/check.cjs
python3 -m http.server 8000 --bind 127.0.0.1 --directory "$out/site"
```

Open [the preview](http://127.0.0.1:8000/). Its installer links point to the
future GitHub release. The local build produces the package and image
for the current CPU in `$out/assets`. For broader runtime checks see
the [native thread test guide](../../tests/native-thread/README.md)
and the [package comparison](../../tests/native-thread/compatibility/README.md).
