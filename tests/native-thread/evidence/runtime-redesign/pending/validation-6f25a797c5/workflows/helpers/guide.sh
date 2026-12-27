#!/bin/bash
set -euo pipefail
cd "$SRC"
tag=$1
export CHROME=/usr/bin/google-chrome NODE_PATH=/tmp/r-site-work/node_modules NATIVE_RSCRIPT="$B/bin/Rscript"
export PLAYWRIGHT_BROWSERS_PATH="$HOME/.cache/ms-playwright"
export R_THREADS_SITE="$SRC/doc/native-threads-guide/_site"
export PATH="$B/bin:$PATH"
quarto render doc/native-threads-guide > "$W/logs/$tag-render" 2>&1
node doc/native-threads-guide/check.cjs > "$W/logs/$tag-browser" 2>&1
tail -4 "$W/logs/$tag-browser"
