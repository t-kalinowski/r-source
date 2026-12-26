/* Standalone reproducer for ThreadSanitizer's function stack accounting.
   Compile with -O1 -g -fno-omit-frame-pointer -fsanitize=thread.
   Compare builds with -D_FORTIFY_SOURCE=3 and -U_FORTIFY_SOURCE. */
#include <setjmp.h>
#include <stdio.h>

static sigjmp_buf target;
static volatile int jumps;

__attribute__((noinline)) static void jump(void)
{
    ++jumps;
    siglongjmp(target, 1);
}

int main(void)
{
    for (int i = 0; i < 1000000; ++i)
        if (!sigsetjmp(target, 0)) jump();
    printf("Completed %d jumps\n", jumps);
    return 0;
}
