This experimental fork of R 4.6.2 runs R functions on native threads in one process. Try it in a fresh session with data you can recreate. Workers support a subset of R and package code.

[Examples and interactive guide](https://t-kalinowski.github.io/r-source/) · [Package compatibility](https://github.com/t-kalinowski/r-source/blob/native-threads-@VERSION@/tests/native-thread/compatibility/README.md) · [Build from source](https://github.com/t-kalinowski/r-source/blob/native-threads-@VERSION@/doc/native-threads.md#build)

| Processor    | Ubuntu 24.04                                                                                                                   | Linux container image                                                                                                                |
| ------------ | ------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------ |
| Intel or AMD | [amd64.deb](https://github.com/t-kalinowski/r-source/releases/download/native-threads-@VERSION@/r-threads-@VERSION@-amd64.deb) | [amd64.tar.gz](https://github.com/t-kalinowski/r-source/releases/download/native-threads-@VERSION@/r-threads-@VERSION@-amd64.tar.gz) |
| 64-bit Arm   | [arm64.deb](https://github.com/t-kalinowski/r-source/releases/download/native-threads-@VERSION@/r-threads-@VERSION@-arm64.deb) | [arm64.tar.gz](https://github.com/t-kalinowski/r-source/releases/download/native-threads-@VERSION@/r-threads-@VERSION@-arm64.tar.gz) |

## Ubuntu 24.04

Download the `.deb` for your processor and run these commands in the download directory.

```sh
sudo apt install "./r-threads-@VERSION@-$(dpkg --print-architecture).deb"
/opt/R/4.6.2-threads/bin/R --vanilla
```

If you already use rig, you can install directly from this release instead.

```sh
sudo rig add --without-pak "https://github.com/t-kalinowski/r-source/releases/download/native-threads-@VERSION@/r-threads-@VERSION@-$(dpkg --print-architecture).deb"
R-4.6.2-threads --vanilla
```

## Docker on macOS, Windows x64 and Linux

The backend requires Linux with glibc. On macOS and Windows, start Docker Desktop with Linux containers. Download the image for your processor and open a terminal in the download folder.

On Apple silicon or ARM64 Linux, run

```sh
docker load -i r-threads-@VERSION@-arm64.tar.gz
docker run --rm -it r-threads:@VERSION@
```

On Windows x64, run these commands in PowerShell. They also work in Terminal on an Intel Mac or x86-64 Linux.

```powershell
docker load -i r-threads-@VERSION@-amd64.tar.gz
docker run --rm -it r-threads:@VERSION@
```

To use your own files, open Terminal or PowerShell in the folder containing them and mount it read-only. Docker starts R in that folder. The container uses Linux packages and discards changes when you quit.

```sh
docker run --rm -it -v "${PWD}:/work:ro" -w /work r-threads:@VERSION@
```

## In the R console

```r
options(threads = 4L)
unlist(mtlapply(1:4, function(i) i^2))
# [1] 1 4 9 16
job <- background(sum, 1:10)
wait(job)
# [1] 55
thread_info()
?background
```

## Try different worker counts

The [π simulation and bootstrap](https://t-kalinowski.github.io/r-source/maps.html#simulation) show the same work at one through five threads. On a six-core i7-8700K the simulation took 142.9 ms with `lapply()` in the fork, 38.4 ms with four workers and 32.0 ms with five. The small bootstrap took 5.11, 1.58 and 1.32 ms respectively. With five workers, increasing the sample size from 272 to 17,408 raised the speedup over the fork's `lapply()` from 3.87× to 4.57×.

Serial code can take longer in the fork. Relative to stock R 4.6.2, five workers ran the simulation 4.26× as fast and the small bootstrap 2.85× as fast. Stock R was faster on a series of very small maps. These are [medians of 15 runs after warmup on the Linux x86-64 preview at `c6c8fefdf3`](https://github.com/t-kalinowski/r-source/blob/native-threads-@VERSION@/tests/native-thread/evidence/examples/README.md).

[Download compare.R](https://t-kalinowski.github.io/r-source/downloads/compare.R) to measure both examples on your machine. The script checks the results against `lapply()` in the same build and prints the times and speedups.

## Using existing packages

On Ubuntu 24.04 x86-64 we tried one operation from each of 200 CRAN packages using unchanged binaries. All 200 matched stock R 4.6.2 in the session and in a background job. The 174 operations we repeated with two and five workers also matched. We excluded 26 operations from repetition because they could interfere with one another.

Keep the default `threads.native = "auto"`. In the individual jobs, 44 needed no exclusive access, 41 resumed after short calls on the session thread and 115 held exclusive access through completion. Other calls can behave differently. See the [results for each package](https://t-kalinowski.github.io/r-source/packages.html#check-a-package) and [validation report](https://github.com/t-kalinowski/r-source/blob/native-threads-@VERSION@/doc/native-thread-validation.md).

## Build details

The builds include R's base and [recommended packages](https://cran.r-project.org/src/base/R-4/R-4.6.2.tar.gz), help and memory profiling. They use the bundled BLAS and LAPACK. X11 and Tcl/Tk windows require a display. The default Docker commands start a terminal session without a display. Java support is disabled. See `SHA256SUMS` for checksums of the four downloads.
