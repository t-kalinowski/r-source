#include <stdio.h>
#include <stdlib.h>
#include "trace.h"

/* Keep formatting and I/O out of the experiment. The quick profile
   currently issues fewer than 4,000 calls including warmups. */
static MapTrace samples[8192];
MapTrace *map_trace = samples;
_Thread_local RunnerTrace runner_trace;

/* The pool lock orders handoffs. Intersect the first call to FUN on
   each active runner to measure actual overlap on the two-input map. */
void trace_handoff(double now)
{
    MapTrace *m = map_trace;
    RunnerTrace *r = &runner_trace;
    r->handoff = now;
    m->last = *r;
    if (r->begin) {
        if (r->begin > m->latest_start) m->latest_start = r->begin;
        if (!m->active || r->end < m->earliest_end) m->earliest_end = r->end;
        ++m->active;
    }
#ifdef TRACE_BASELINE
    m->scan += r->scanned - r->scan;
    m->retirement += r->retired - r->retire;
#endif
}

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
                 "stack,invoke,loop,cleanup,retire,handoff,publish,release,total");
#ifdef TRACE_BASELINE
    fprintf(out, ",scan,retirement,order");
#endif
    fprintf(out, ",pool,evaluator,workers,launch,eager,deferred,overlap,active\n");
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
        fprintf(out, ",%.3f", 1e6 * (m->finish - m->start));
#ifdef TRACE_BASELINE
        fprintf(out, ",%.3f,%.3f,%.3f", 1e6 * m->scan, 1e6 * m->retirement,
                1e6 * m->order);
#endif
        fprintf(out, ",%.3f,%.3f,%.3f,%.3f,%.3f,%.3f", 1e6 * m->pool,
                1e6 * m->evaluator, 1e6 * m->workers, 1e6 * m->launch,
                1e6 * m->eager, 1e6 * r->deferred);
        double overlap = m->earliest_end - m->latest_start;
        fprintf(out, ",%.3f,%d\n", m->active > 1 && overlap > 0 ? 1e6 * overlap : 0,
                m->active);
    }
    if (fclose(out)) abort();
}
