/* Width one. The sole worker owns these counts until shutdown joins it. */
#include <stdio.h>
#include <stdlib.h>

typedef struct RLiveStacks RLiveStacks;
extern RLiveStacks *__real_R_live_new_stacks(int);
extern void __real_R_live_free_stacks(RLiveStacks *);
extern void __real_R_live_init_evaluator(void);
extern __attribute__((visibility("hidden"))) void (*R_thread_prepare_exit)(void);

static unsigned allocated, released, peak;
static void (*shutdown_pool)(void);

static void report(void)
{
    R_thread_prepare_exit = shutdown_pool;
    shutdown_pool();
    fprintf(stderr, "STACKS %u %u %u\n", allocated, released, peak);
}

void __wrap_R_live_init_evaluator(void)
{
    shutdown_pool = R_thread_prepare_exit;
    R_thread_prepare_exit = report;
    __real_R_live_init_evaluator();
}

RLiveStacks *__wrap_R_live_new_stacks(int index)
{
    if (index) abort();
    RLiveStacks *stacks = __real_R_live_new_stacks(index);
    if (!stacks) abort();
    ++allocated;
    if (allocated - released > peak) peak = allocated - released;
    return stacks;
}

void __wrap_R_live_free_stacks(RLiveStacks *stacks)
{
    ++released;
    __real_R_live_free_stacks(stacks);
}
