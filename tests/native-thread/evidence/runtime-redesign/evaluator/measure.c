#include <valgrind/callgrind.h>
void record_start(void)
{
    CALLGRIND_START_INSTRUMENTATION;
    CALLGRIND_ZERO_STATS;
}
void record_end(char **name)
{
    CALLGRIND_DUMP_STATS_AT(*name);
    CALLGRIND_STOP_INSTRUMENTATION;
}
