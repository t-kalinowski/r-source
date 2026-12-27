/* Both stacks on a worker share a sample across each swapcontext().
   The arriving stack must reload the pointer set by the departing one. */
typedef struct {
    const char *kind;
    double previous, start, end;
    int maps, futures;
} Transfer;

static _Thread_local Transfer *volatile pending;
/* Count only fresh jobs. Snapshot both counts before timing a transfer. */
static _Thread_local int maps_started, futures_started;
enum { TRACE_CAPACITY = 32768 };
static struct {
    int count;
    Transfer samples[TRACE_CAPACITY];
} trace[2];

static void trace_depart(int worker, const char *kind)
{
    if (worker >= 2 || trace[worker].count == TRACE_CAPACITY) abort();
    Transfer *t = &trace[worker].samples[trace[worker].count++];
    pending = t;
    t->kind = kind;
    t->maps = maps_started;
    t->futures = futures_started;
    t->previous = R_live_time();
    t->start = R_live_time();
}

static void trace_arrive(void)
{
    double now = R_live_time();
    pending->end = now;
}

static void trace_report(void)
{
    FILE *out = fopen(getenv("R_SWITCH_TRACE"), "w");
    if (!out) abort();
    fprintf(out, "worker,kind,ns,clock_ns,maps,futures\n");
    for (int w = 0; w < 2; ++w) {
        for (int i = 0; i < trace[w].count; ++i) {
            Transfer *t = &trace[w].samples[i];
            fprintf(out, "%d,%s,%.0f,%.0f,%d,%d\n", w, t->kind, (t->end - t->start) * 1e9,
                    (t->start - t->previous) * 1e9, t->maps, t->futures);
        }
    }
    if (fclose(out)) abort();
}
