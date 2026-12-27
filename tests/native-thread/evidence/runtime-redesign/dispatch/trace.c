#include <stdio.h>
#include <stdlib.h>
#include "trace.h"

/* Keep formatting and I/O out of the experiment. The quick profile
   currently issues fewer than 4,000 calls including warmups. */
static MapTrace samples[8192];
MapTrace *map_trace = samples;
_Thread_local RunnerTrace runner_trace;

void trace_finish(int inputs, double now)
{
    map_trace->inputs = inputs;
    map_trace->finish = now;
    if (++map_trace == samples + sizeof(samples) / sizeof(samples[0])) {
        fprintf(stderr, "map trace buffer exhausted\n");
        abort();
    }
}

void trace_report(void)
{
    FILE *out = fopen(getenv("R_MAP_TRACE"), "w");
    if (!out) abort();
    fprintf(out, "inputs,runners,prepare,setup,rng,submit,wake,late,admit,"
                 "stack,invoke,loop,cleanup,retire,handoff,publish,release,total\n");
    for (MapTrace *m = samples; m < map_trace; ++m) {
        const RunnerTrace *r = &m->last;
        const double t[] = {
            m->start, m->setup, m->rng, m->submit, m->queue, m->first,
            r->admit, r->execute, r->invoke, r->loop, r->done, r->retire,
            r->retired, r->handoff, m->returned, m->finish
        };
        fprintf(out, "%d,%d", m->inputs, m->runners);
        for (size_t i = 1; i < sizeof(t) / sizeof(t[0]); ++i)
            fprintf(out, ",%.3f", 1e6 * (t[i] - t[i - 1]));
        fprintf(out, ",%.3f\n", 1e6 * (m->finish - m->start));
    }
    if (fclose(out)) abort();
}
