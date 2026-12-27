set pagination off
set confirm off
set breakpoint pending on
set print frame-arguments none
set print thread-events off
set $region = 0
set $watching = 0
break R_live_start_promise_write
commands 1
  silent
  set $opens = $opens + 1
  printf "PROMISE region=%d object=%p\n", $region, $rdi
  bt 6
  continue
end
disable 1
break R_live_finish_promise_write
commands 2
  silent
  set $closes = $closes + 1
  continue
end
disable 2
break do_gctime
commands 3
  silent
  if $watching
    disable 1 2
    set $watching = 0
    printf "WINDOWS region=%d opens=%d closes=%d\n", $region, $opens, $closes
  else
    set $region = $region + 1
    set $opens = 0
    set $closes = 0
    set $watching = 1
    enable 1 2
  end
  continue
end
run
