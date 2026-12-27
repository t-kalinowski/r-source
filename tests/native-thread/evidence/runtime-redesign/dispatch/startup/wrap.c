#include <stdio.h>
extern double R_live_time(void);
extern void __real_R_live_init_evaluator(void);

void __wrap_R_live_init_evaluator(void)
{
    double begin = R_live_time();
    __real_R_live_init_evaluator();
    double end = R_live_time();
    fprintf(stderr, "init_us=%.3f\n", (end - begin) * 1e6);
}
