#include <valgrind/callgrind.h>
void measure_start(void) {
    CALLGRIND_START_INSTRUMENTATION;
    CALLGRIND_ZERO_STATS;
}
void measure_end(void) {
    CALLGRIND_STOP_INSTRUMENTATION;
}
