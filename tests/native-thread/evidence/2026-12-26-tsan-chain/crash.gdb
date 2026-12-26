set pagination off
set debuginfod enabled off
set confirm off
run
bt 65
info threads
print thr->shadow_stack_pos - thr->shadow_stack
print thr->shadow_stack_end - thr->shadow_stack
print thr->shadow_stack_pos
print thr->shadow_stack_end
x/24ga thr->shadow_stack_pos - 24
thread apply all bt 12
