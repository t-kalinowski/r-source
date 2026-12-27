/* One process runs only the quick identity case at width zero. */
#include <time.h>

typedef long long Stamp;
typedef struct {
    Stamp start, begin[2], end[2], finish, check;
} SerialCall;

static SerialCall samples[4096];
static size_t used;

static inline Stamp now_ns(void)
{
    struct timespec t;
    if (clock_gettime(CLOCK_MONOTONIC, &t)) abort();
    return 1000000000LL * t.tv_sec + t.tv_nsec;
}

static void report_calls(void)
{
    FILE *file = fopen(getenv("R_SERIAL_TRACE"), "w");
    if (!file) abort();
    for (size_t i = 0; i < used; ++i) {
        const SerialCall *s = &samples[i];
        fprintf(file, "%lld,%lld,%lld,%lld\n", s->finish - s->start,
                s->end[0] - s->begin[0], s->end[1] - s->begin[1],
                s->check - s->finish);
    }
    if (fclose(file)) abort();
}

static SerialCall *begin_sample(SEXP call)
{
    /* Touch all pages before the benchmark's timed calls. Each
       workload computes its reference answer with lapply first. */
    static bool ready;
    if (!ready) {
        memset(samples, -1, sizeof(samples));
        if (atexit(report_calls)) abort();
        ready = true;
    }
    /* Exclude the reference lapply(x, fun) and unrelated startup calls. */
    if (TYPEOF(call) != LANGSXP || TYPEOF(CAR(call)) != SYMSXP ||
        strcmp(CHAR(PRINTNAME(CAR(call))), "operation")) return NULL;
    if (used >= sizeof(samples) / sizeof(*samples)) abort();
    return &samples[used++];
}
