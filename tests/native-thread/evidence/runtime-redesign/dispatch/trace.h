/* Private to the diagnostic build. One map at a time, no suspensions. */
typedef struct {
    double admit, execute, invoke, loop, done, retire, retired, handoff;
    double begin, end, deferred;
#ifdef TRACE_BASELINE
    double scan, scanned;
#endif
} RunnerTrace;

typedef struct {
    double start, setup, rng, submit, queue, first, returned, finish;
    double pool, evaluator, workers, launch, eager;
    RunnerTrace last;
    double latest_start, earliest_end;
    int runners, inputs, active;
#ifdef TRACE_BASELINE
    double order, scan, retirement;
#endif
} MapTrace;

extern _Thread_local RunnerTrace runner_trace;
extern MapTrace *map_trace;
void trace_handoff(double);
void trace_finish(int, double);
void trace_report(void);
