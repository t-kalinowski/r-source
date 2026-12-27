# LeakSanitizer at session exit

These six short checks use the Linux AddressSanitizer build at
`6f25a797c5`. Run in a writable directory with an absolute path to
the ASan build's `Rscript`. The measurements used CPUs 9 and 10.

```sh
taskset -c 9,10 bash run.sh "$asan/bin/Rscript"
```

The [driver](run.sh) enables leak detection and uses
`setarch x86_64 -R` for each fresh process. It records stderr and
stdout in a log named after each script. A pass requires a successful
exit and LeakSanitizer's thread scan in that process's log.

- [Startup](startup.R) exits without using the pool.
- [Serial](control.R) runs 32 calls to `lapply(1:2, identity)`.
- [Parallel](maps.R) runs 32 calls to `mtlapply(1:2, identity)`.
- [Parents](parents.R) queues 12 parents on one worker. Each parent
  maps two inputs whose children request the same lazy argument.
  The caller waits on a future while computing the argument once.
- [Park](park.R) reduces the width from two to one while two calls
  wait for a producer. It collects, cancels one, finishes the other
  and submits another job.
- [Pending](pending.R) exits with a parked call waiting on a
  continuation of its own result.

Each script ends with normal session shutdown. All six passed and
the logs showed LeakSanitizer scanning only the session thread.
ASan warned that support for `makecontext()` and `swapcontext()`
is incomplete in the four processes that started workers.
LeakSanitizer checks unreachable allocations. Reachable storage
retained by the interpreter can still use memory at shutdown.
