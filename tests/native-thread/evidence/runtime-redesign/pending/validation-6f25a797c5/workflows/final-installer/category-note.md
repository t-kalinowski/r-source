# The proxy initialization count

The only changed access category relative to the `edd2341600` installer
replay is the five-worker `proxy` case at version 0.4-29. The operation
is `as.numeric(proxy::dist(matrix(1:6, 2)))`.

The earlier jobs recorded two promotions and three host-only calls. The
new jobs record one promotion and four host-only calls. In both runs,
each of the five jobs has exactly one native call and one host call,
records exclusive access and returns the value matching stock R. The
native binary and all five serialized results matched the reference.

The package selects the Euclidean method through `pr_DB$get_entry()`.
That registry method is a closure `function(...) f(...)`, with `f`
captured from `.get_entry`. R's shared lookup handles an ordinary
unforced promise by requesting its evaluation and acquiring the session
heap. Later readers can use the cached value. The source therefore
permits access counts to depend on which readers reach shared
initialization before its value is cached.

This accounts for a permitted source of variation. The replay records
do not identify the exact promise that triggered each promotion. The
operation was not rerun. The function bodies were inspected in a fresh
stock session, and both original job files are preserved. The counts
describe these launches and do not establish concurrent native execution.

Other differences in `sass`, `callr`, `parallelly` and `pak` changed
request counts without changing an access category or any result.
