/* Private to the diagnostic build. One map at a time, no suspensions. */
typedef struct {
    double admit, execute, invoke, loop, done, retire, retired, handoff;
#ifdef TRACE_BASELINE
    double scan, scanned;
    int worked;
#endif
} RunnerTrace;

typedef struct {
    double start, setup, rng, submit, queue, first, returned, finish;
    RunnerTrace last;
    int runners, inputs;
#ifdef TRACE_BASELINE
    double order, scan, retirement;
    int active;
#endif
} MapTrace;

extern _Thread_local RunnerTrace runner_trace;
extern MapTrace *map_trace;
void trace_finish(int, double);
void trace_report(void);
