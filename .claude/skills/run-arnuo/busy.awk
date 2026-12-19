# Summarizes a `sample` report for driver.sh busy: how busy the main thread was, and which threads ran.
#
# `sample` prints a call tree per thread. A node's count is the number of samples in which that frame was
# on the stack; what a frame did itself ("self" samples) is its count minus its children's. Counting self
# samples by frame tells running apart from waiting:
#   - the main thread is idle only while its run loop waits for events: self samples of mach_msg2_trap
#     under __CFRunLoopServiceMachPort. A synchronous XPC or WindowServer call also ends in
#     mach_msg2_trap, but the thread is blocked on it, not idle, so it counts as busy.
#   - another thread runs in every self sample that isn't a blocking wait (condition wait, mach_msg,
#     workqueue park, ...). A thread header's own count includes the time it was blocked, so ranking by
#     it would put a parked thread next to a spinning one.
# A thread can appear under several headers (one per dispatch queue it ran on); they are merged by id.

function depth_of(line) { return match(line, /[0-9]/) }
function func_of(line,   s) {
    s = line; sub(/^[ +!:|]*[0-9]+ /, "", s); sub(/  \(in .*$/, "", s); sub(/ \+ [0-9]+ .*$/, "", s)
    return s
}
function is_wait(f) {
    return f ~ /^(mach_msg2_trap|mach_msg_trap|__psynch_cvwait|__psynch_mutexwait|__psynch_rw_(rd|wr)lock|__workq_kernreturn|__ulock_wait2?|__semwait_signal|semaphore_(timed)?wait_trap|kevent(64|_id|_qos)?|__select|__pselect|poll|__sigsuspend|__wait4|__accept|__recvfrom|__read_nocancel|read)$/
}
# Closes nodes deeper than or as deep as d, crediting each one's self samples to the current thread.
function pop_to(d,   f, self, i, under_wait_loop) {
    while (top > 0 && dep[top] >= d) {
        f = fn[top]; self = cnt[top] - kids[top]
        if (self > 0) {
            if (!is_wait(f)) run[tid] += self
            else if (tid == main_tid && f ~ /^mach_msg2?_trap$/) {
                under_wait_loop = 0
                for (i = 1; i < top; i++) if (fn[i] == "__CFRunLoopServiceMachPort") under_wait_loop = 1
                if (under_wait_loop) idle += self
            }
        }
        top--
    }
}

/^Call graph:/ { in_graph = 1; next }
in_graph && /^Total number in stack/ { pop_to(0); in_graph = 0 }
!in_graph { next }

/^    [0-9]+ Thread_/ {
    pop_to(0)
    total = $1; t = $2; sub(/:$/, "", t); tid = t
    name = $0; sub(/^ *[0-9]+ Thread_[0-9]+:? */, "", name)
    sub(/^DispatchQueue_[0-9]+: */, "", name); sub(/  \((serial|concurrent)\)$/, "", name)
    # The main thread is headed "DispatchQueue_1: com.apple.main-thread" while it ran only on the main
    # queue, and "Main Thread   DispatchQueue_<multiple>" once it also ran other queues' blocks (such as
    # Core Image work while drawing an SVG), so both are matched.
    if (name ~ /com\.apple\.main-thread/ || name ~ /^Main Thread/) { main_tid = tid; main_total += total }
    seen[tid] = 1
    if (name != "" && index(names[tid], name) == 0) names[tid] = names[tid] (names[tid] == "" ? "" : " + ") name
    if (total > samples) samples = total
    next
}
/^    [+!:| ]*[0-9]+ / {
    d = depth_of($0); pop_to(d)
    c = substr($0, d) + 0
    if (top > 0) kids[top] += c
    top++; dep[top] = d; cnt[top] = c; kids[top] = 0; fn[top] = func_of($0)
    next
}

END {
    pop_to(0)
    if (main_tid == "") { print "no main thread in the sample"; exit 1 }
    busy = main_total - idle
    printf "main thread busy %d of %d samples (idle = waiting for events in its run loop)\n", busy, main_total
    print "threads by samples running (not blocked), of " samples ":"
    for (t in seen) if (t != main_tid && run[t] > 0) {
        ran++; printf "%8d  %s\n", run[t], (names[t] == "" ? t : names[t]) | "sort -rn | head -6"
    }
    if (!ran) print "    (none)"
}
