set pagination off
set debuginfod enabled off
set confirm off
set breakpoint pending on
set language c++
set $submissions = 0
break R_live_submit
commands
silent
set $submissions = $submissions + 1
if $submissions == 1 || $submissions % 512 == 0
set $thr = ((struct __tsan::ThreadState *) &__tsan::cur_thread_placeholder)->current
printf "submission %d, shadow stack depth %ld\n", $submissions, $thr->shadow_stack_pos - $thr->shadow_stack
end
continue
end
run
