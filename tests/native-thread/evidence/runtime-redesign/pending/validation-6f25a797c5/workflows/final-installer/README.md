# Final installer checks

The source revision is `6f25a797c5`. The scripts use the existing release
capture and compatibility runners and preserve the earlier release
directories. The release build uses three compiler jobs with the existing
configuration and compiler flags.

The package is built from the selected Git archive. Its fresh runtime
image starts from the cached `edd2341600` runtime dependencies and runs
`dpkg --install` on only the newly built package, with networking disabled.
The Ubuntu dependency and matching R source-archive layers are unchanged
from that earlier build. All validation containers use cached images and
disabled networking.

Run from the selected source tree after exporting `SRC`, `W`, `STOCK`
and `PREV` to the existing study paths.

```sh
bash "$W/final-installer/run.sh" 6f25a797c5
bash "$W/final-installer/startup-retry.sh" 6f25a797c5
```

The sequence builds and captures the Ubuntu package, checks its basic
entry points, repeats the 200-package comparison, exercises additional
installed-runtime cases, independently verifies all 2,218 serialized
answers, runs the full 137-check suite and checks all 29 base and
recommended packages.

Outputs are in `release-6f25a797c5`, `compat/compare-6f25a797c5`,
`check-all/6f25a797c5` and `final-installer/results-6f25a797c5` under
the study directory. The last directory has one log for each step,
the package and runtime file manifests and `checks.json`.

The final audit compares every declared package path, file content,
permission, owner and symlink target with the fresh runtime image and
checks that the installed prefix has no additional paths. It compares
the shared library's text before installation and after the upstream
checks, its 144-byte static TLS segment and all 42 public
headers against the captured build. The historical stock installation
differs only in generated `Rversion.h` revision metadata. The existing
compatibility audit checks exported symbols and package imports.

The [proxy note](category-note.md) records the one changed access
category in the five-worker replay and the limits of that observation.

The cached base retains its original image ID. The wrapper adds the
local tag `r-runtime-check:installer-base-6f25a797c5` for the build.
