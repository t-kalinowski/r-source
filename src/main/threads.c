/* Experimental native thread scheduler.
 *
 * Copyright (C) 2026
 * Distributed under the same GPL-2-or-3 terms as R.
 *
 * Direct closure calls use the session's object space and worker-local
 * evaluation state. Expression snapshots use the isolated evaluators and
 * vector leases in threadbridge.c. Both use the same pool and futures.
 */
#ifndef _GNU_SOURCE
# define _GNU_SOURCE 1
#endif
#ifdef HAVE_CONFIG_H
# include <config.h>
#endif
#include <Defn.h>
#include <Internal.h>
#include <Rthread.h>
#include <Rthreadbridge.h>
#include <Rembedded.h>
#include <limits.h>
#define R_INTERFACE_PTRS 1
#include <Rinterface.h>

/* These ordinary globals are private to one link map. */
attribute_hidden int R_thread_worker;
attribute_hidden R_THREAD_LOCAL struct RCNTXT *R_thread_pointer_owner;
attribute_hidden void (*R_thread_main_native_barrier)(void);
attribute_hidden void (*R_thread_completion_handler)(void *);
attribute_hidden void (*R_thread_prepare_exit)(void);
static int (*worker_cancelled)(void *);
static void (*worker_checkpoint)(void *);
static void *worker_cancel_data;

/* Only the evaluator calls this, between expressions or instructions.
   Raw payload pointers do not survive a bytecode instruction. Preserve
   any pointer held by an enclosing C caller across nested R evaluation. */
attribute_hidden void R_thread_eval_interrupt(struct RCNTXT *pointer_owner)
{
    if (worker_cancel_data) {
        R_thread_pointer_owner = pointer_owner;
        if (!pointer_owner) worker_checkpoint(worker_cancel_data);
    }
    R_CheckUserInterrupt();
}

attribute_hidden void R_thread_check_cancel(void)
{
    if (worker_cancelled && worker_cancelled(worker_cancel_data))
        error("background computation cancelled");
}

attribute_hidden void R_thread_native_barrier(void)
{
    if (R_thread_worker)
        error("native extension calls are not supported in a background interpreter");
    R_THREAD_MAIN_BARRIER();
}

#define RT_MAX_WORKERS 8
#define RT_MAX_BATCHES (4 * RT_MAX_WORKERS)

attribute_hidden int R_thread_width(void)
{
    SEXP setting = GetOption1(install("threads"));
    if (isNull(setting)) return 2;
    double n;
    if (OBJECT(setting) || (TYPEOF(setting) != INTSXP && TYPEOF(setting) != REALSXP) ||
        XLENGTH(setting) != 1 || !R_FINITE(n = asReal(setting)) ||
        n < 1 || n > RT_MAX_WORKERS || n != (int)n)
        error("options(threads=) must be an integer from 1 to %d in this experimental backend",
              RT_MAX_WORKERS);
    return (int)n;
}

#if defined(__linux__) && defined(__GLIBC__) && defined(HAVE_PTHREAD)
#define R_NATIVE_THREADS 1
#include <pthread.h>
#include <stdatomic.h>
#include <dlfcn.h>
#include <link.h>
#include <unistd.h>
#include <fcntl.h>
#include <time.h>
#include <errno.h>
#include <signal.h>
#include <sys/eventfd.h>
#include <R_ext/eventloop.h>

#define RT_ERROR_SIZE 4096

/* A map can unwind before its last worker notices cancellation. Only
   the session changes the reference count. The index assigns work, it
   does not publish any data between workers. */
struct RLiveMap {
    _Atomic R_xlen_t next;
    int refs;
};

attribute_hidden R_xlen_t R_live_claim(RLiveJob *job)
{
    return atomic_fetch_add_explicit(&job->map->next, 1, memory_order_relaxed);
}

static void drop_map(struct RLiveMap *map)
{
    if (map && !--map->refs) free(map);
}

typedef enum {
    RT_QUEUED, RT_RUNNING, RT_PUBLISHING, RT_SUCCESS, RT_FAILED, RT_CANCELLED
} RTState;
typedef struct RTWorker RTWorker;
typedef struct RTWatch RTWatch;
typedef struct {
    RTWatch *waiting, *ready, *spare;
    int fd, pending, count;
} RTEventSet;
struct RTWatch {
    RTEventSet *set;
    RTWatch *next, **previous; /* waiting or ready list in the set */
    RTWatch *sibling, **owner; /* subscriptions on the same task */
    int key;
    R_xlen_t registrations;
};
typedef struct { RTTask *head, *tail; } RTQueue;
typedef struct RTLink {
    RTTask *child;
    RTDependency *input;
    struct RTLink *previous, *following;
} RTLink;
typedef struct {
    char ***environment;
    char **source;
    const char *home, *tempdir;
    void (*checkpoint)(void *);
} RTStartup;

struct RTTask {
    RTGraph *input, *result;
    RLiveJob *live;
    union {
        RTSlice slice;              /* snapshot map */
        RTDependency predecessor;   /* direct continuation */
    };
    RTTask *next, **previous, *reap_next;
    RTTask *queue_next, *queue_previous;
    RTLink *consumers, *last_consumer;
    RTWatch *watches;
    size_t remaining, snapshot_consumers;
    atomic_int cancel;
    RTState state, outcome;
    int handle; /* held by an R future or the active map */
    int reap_queued, event_fd;
    int shared, borrows_main, dependency_failed;
    unsigned long sequence;
    size_t input_shared_bytes, input_snapshot_bytes;
    size_t result_shared_bytes, result_snapshot_bytes;
    size_t worker_copy_bytes;
    RTWorker *worker;
    char *error;
    RTLink links[]; /* one per dependency, in input order */
};
struct RTWorker {
    pthread_t thread;
    pthread_cond_t wake;
    int reading; /* this worker can read until its next checkpoint */
    RLiveJob *unmarked; /* jobs that first borrowed an object while waiting */
    int initialized, bootstrap, snapshot_state, index, idle, dirty, collect_requested;
    unsigned long started;
    RTTask *waiting_for;
    RLiveJob *waiter; /* parked for a producer or a map argument */
    char error[RT_ERROR_SIZE];
    void *handle;
    int (*initialize)(RTEnqueue, void *, const RTStartup *, char *, size_t);
    int (*execute)(RTGraph *, RTSlice, RTGraph **, size_t *, char *, size_t,
                   int (*)(void *), void *);
    void (*collect)(void);
    RTRelease *releases;
};

/* Only the original namespace uses this pool. Worker namespace copies remain
   unused. Every state transition is under pool_mutex; cancellation is atomic. */
static pthread_mutex_t pool_mutex = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t main_wake = PTHREAD_COND_INITIALIZER;
static RTWorker workers[RT_MAX_WORKERS];
static int worker_count, pool_limit, pool_started, outstanding, reaping, shutting_down;
static int snapshot_count, launched_workers, pending_snapshots;
static char **snapshot_environment;
static char snapshot_error[RT_ERROR_SIZE];
static int readers;
static atomic_int detaching;
static pthread_cond_t resume_readers = PTHREAD_COND_INITIALIZER;
static unsigned long started_sequence, completed_sequence;
static RTTask *all_tasks, *reap_tasks;
static RTQueue ready, handoffs;
static int publishing;
static int waiting_batches; /* direct map completions still needed by this wait */
static int live_tasks;
static RTRelease *main_releases;
static int notification_pipe[2] = {-1, -1};
static char *worker_library;
static SEXP future_tag, events_tag;
static pid_t pool_pid;
static void future_finalizer(SEXP);

/* A running direct evaluator is either reading session objects, parked
   for GC, or waiting for a session operation. Only the first counts as
   a reader. Never hold pool_mutex over a call into the R evaluator. */
attribute_hidden int R_live_jobs;
static int live_readers, servicing, pause_depth, any_waiters;
static atomic_int session_waiting;
static int table_readers;
static int joint_required;
static size_t young_collections, joint_collections;
static size_t completed_requests, completed_session_requests;
static RLivePause pause_reason;
static double parked_at, park_seconds, gc_pause_seconds, native_pause_seconds;
static atomic_int live_paused, requests_pending, publication_pending;
enum { LIVE_IDLE, LIVE_REQUEST, LIVE_MAP_DOT, LIVE_RESULT };
static RLiveJob *requests;
static RLiveJob *forcing_dot; /* session only */
static pthread_cond_t live_wake = PTHREAD_COND_INITIALIZER;

static int terminal(RTState state) { return state >= RT_SUCCESS; }

static void signal_event(int fd)
{
    while (eventfd_write(fd, 1) < 0 && errno == EINTR) {}
}

static void link_watch(RTWatch **head, RTWatch *watch)
{
    watch->previous = head;
    watch->next = *head;
    if (*head) (*head)->previous = &watch->next;
    *head = watch;
}

static void unlink_watch(RTWatch *watch)
{
    *watch->previous = watch->next;
    if (watch->next) watch->next->previous = watch->previous;
}

/* The scheduler only moves existing subscriptions. A single notification
   stays readable from the first completion until the set is drained. */
static void ready_watch_locked(RTWatch *watch)
{
    RTEventSet *set = watch->set;
    unlink_watch(watch);
    if (!set->count++) signal_event(set->fd);
    link_watch(&set->ready, watch);
}

static void recycle_watch_locked(RTWatch *watch, int completed)
{
    RTEventSet *set = watch->set;
    unlink_watch(watch);
    *watch->owner = watch->sibling;
    if (watch->sibling) watch->sibling->owner = watch->owner;
    watch->next = set->spare;
    set->spare = watch;
    --set->pending;
    if (completed && !--set->count) {
        eventfd_t value;
        while (eventfd_read(set->fd, &value) < 0 && errno == EINTR) {}
    }
}

static const char *task_error(const RTTask *task)
{
    if (task->state == RT_CANCELLED) return "cancelled";
    return task->error ? task->error : "could not allocate worker error message";
}

static void wake_worker_locked(RTWorker *worker)
{
    if (!worker->idle) return;
    worker->idle = 0;
    pthread_cond_signal(&worker->wake);
}

static RTTask *next_for_worker(RTWorker *worker)
{
    if (worker->index >= pool_limit) return NULL;
    RTTask *next = ready.head;
    while (next && (next->live ? live_paused : worker->index >= snapshot_count))
        next = next->queue_next;
    return next;
}

/* A submission needs at most one additional worker. Each dequeue hands
   remaining work to another idle worker, including a whole fan-out from
   one predecessor. Each worker must also wake for its own release queue. */
static void dispatch_locked(void)
{
    if (detaching || !ready.head) return;
    for (int i = 0; i < RT_MAX_WORKERS; ++i)
        if (workers[i].idle && next_for_worker(&workers[i])) {
            wake_worker_locked(&workers[i]);
            return;
        }
}

/* A queued task with no missing inputs is in the FIFO. Otherwise each
   predecessor has a link to it. Keep those links until evaluation and
   result capture have finished, even after the last R handle dies. */
static void enqueue_locked(RTQueue *queue, RTTask *task)
{
    task->queue_previous = queue->tail;
    if (queue->tail) queue->tail->queue_next = task;
    else queue->head = task;
    queue->tail = task;
}

static void dequeue_locked(RTQueue *queue, RTTask *task)
{
    RTTask *prev = task->queue_previous, *next = task->queue_next;
    if (prev) prev->queue_next = next;
    else queue->head = next;
    if (next) next->queue_previous = prev;
    else queue->tail = prev;
    task->queue_next = task->queue_previous = NULL;
}

static RTDependency *dependencies(RTTask *task)
{
    if (task->live)
        return task->predecessor.parent ? &task->predecessor : NULL;
    return R_thread_dependencies(task->input);
}

static int needs_snapshot(RTTask *task)
{
    return task->live && task->state == RT_SUCCESS &&
        !task->result && task->snapshot_consumers;
}

static void schedule_reap_locked(RTTask *task)
{
    if (!terminal(task->state) || task->reap_queued) return;
    if (!needs_snapshot(task) && !task->input && (task->handle || task->consumers)) return;
    /* The main evaluator may be the only consumer of the wakeup. This
       includes cancellation after the last R handle was collected. */
    if (task->live) publication_pending = 1;
    task->reap_queued = 1;
    task->reap_next = reap_tasks;
    reap_tasks = task;
}

static void fail_dependency(RTTask *child, const RTTask *parent)
{
    child->dependency_failed = 1;
    child->error = malloc(RT_ERROR_SIZE);
    if (child->error)
        snprintf(child->error, RT_ERROR_SIZE, "%s%s",
                 parent->dependency_failed ? "" : "dependency failed: ", task_error(parent));
}

/* Queue terminal transitions on a local work list. Failure can travel
   down a graph and cancellation back up it, without recursion or needing
   an idle worker. A state becomes terminal before processing its edges,
   so a diamond can enqueue its common descendant only once. */
static void retire_locked(RTTask **todo, RTTask *task, RTState state)
{
    if (task->state == RT_QUEUED && !task->remaining) dequeue_locked(&ready, task);
    /* A stopped evaluator has no more work for a worker, but its result
       and its input roots still need the session. Preserve FIFO order. */
    if (task->live && task->state != RT_PUBLISHING) {
        task->state = RT_PUBLISHING;
        task->outcome = state;
        enqueue_locked(&handoffs, task);
        ++publishing;
        publication_pending = 1;
        return;
    }
    task->state = state;
    task->queue_next = *todo;
    *todo = task;
}

static void signal_cancel_locked(RTTask *task)
{
    atomic_store(&task->cancel, 1);
    /* A suspended request is no longer on the session's work list. */
    if (task->live && (task->live->pending == LIVE_MAP_DOT ||
                       task->live->pending == LIVE_RESULT)) {
        task->worker->waiting_for = NULL;
        task->worker->waiter = NULL;
        task->live->pending = LIVE_IDLE;
        pthread_cond_broadcast(&live_wake);
    }
}

static void request_cancel_locked(RTTask **todo, RTTask *task)
{
    if (task->state >= RT_PUBLISHING) return;
    signal_cancel_locked(task);
    if (task->state == RT_QUEUED) retire_locked(todo, task, RT_CANCELLED);
}

static void finish_task_locked(RTTask *first, RTState state)
{
    RTTask *todo = NULL;
    retire_locked(&todo, first, state);
    while (todo) {
        RTTask *task = todo;
        todo = task->queue_next;
        task->queue_next = NULL;
        task->sequence = ++completed_sequence;
        --outstanding;
        if (!task->live) --pending_snapshots;
        for (RTLink *e = task->consumers; e; e = e->following) {
            RTTask *child = e->child;
            if (child->state >= RT_PUBLISHING) continue;
            if (task->state == RT_SUCCESS) {
                if (task->live && !child->live) continue; /* needs a snapshot */
                if (!child->live && !e->input->result) e->input->result = task->result;
                if (--child->remaining == 0) enqueue_locked(&ready, child);
            } else {
                fail_dependency(child, task);
                retire_locked(&todo, child, RT_FAILED);
            }
        }
        RTLink *e = task->links;
        for (RTDependency *d = dependencies(task); d; d = d->next, e++) {
            RTTask *parent = d->parent;
            if (!task->live) --parent->snapshot_consumers;
            if (e->previous) e->previous->following = e->following;
            else parent->consumers = e->following;
            if (e->following) e->following->previous = e->previous;
            else parent->last_consumer = e->previous;
            if (!parent->consumers && !parent->handle)
                request_cancel_locked(&todo, parent);
            schedule_reap_locked(parent);
        }
        schedule_reap_locked(task);
        /* Registered once, written once, never drained. The event remains
           readable for all subscribers until the future is finalized. */
        if (task->event_fd >= 0) signal_event(task->event_fd);
        for (RTWatch *w = task->watches; w; w = w->sibling)
            ready_watch_locked(w);
    }
    /* Successful batches have no independent observers. While the
       session waits for a map, only its last such completion needs a
       notification. Deliver warnings, failures and futures immediately. */
    if (waiting_batches && first->state == RT_PUBLISHING &&
        first->live->map && state == RT_SUCCESS && !first->live->has_warnings &&
        --waiting_batches) {
        dispatch_locked();
        return;
    }
    waiting_batches = 0;
    if (any_waiters) pthread_cond_broadcast(&live_wake);
    dispatch_locked();
    pthread_cond_signal(&main_wake);
}

static void cancel_task_locked(RTTask *task)
{
    if (task->state == RT_QUEUED) finish_task_locked(task, RT_CANCELLED);
    else if (task->state == RT_RUNNING)
        signal_cancel_locked(task);
}

static void schedule_task_locked(RTTask *task)
{
    RTLink *e = task->links;
    for (RTDependency *d = dependencies(task); d; d = d->next, e++) {
        RTTask *parent = d->parent;
        if (!task->live) ++parent->snapshot_consumers;
        e->input = d;
        e->child = task;
        e->previous = parent->last_consumer;
        if (e->previous) e->previous->following = e;
        else parent->consumers = e;
        parent->last_consumer = e;
        if (parent->state == RT_SUCCESS) {
            if (task->live) continue; /* box already published */
            if (parent->result) d->result = parent->result;
            else {
                ++task->remaining;
                schedule_reap_locked(parent);
            }
        } else {
            ++task->remaining;
            if (terminal(parent->state) && !task->dependency_failed)
                fail_dependency(task, parent);
        }
    }
    if (task->dependency_failed) finish_task_locked(task, RT_FAILED);
    else if (!task->remaining) {
        enqueue_locked(&ready, task);
        dispatch_locked();
    }
}

static void notify_main(void)
{
    if (notification_pipe[1] >= 0) {
        unsigned char byte = 1;
        /* Nonblocking, coalescing notification. A full pipe is already ready. */
        ssize_t written;
        do { written = write(notification_pipe[1], &byte, 1); }
        while (written < 0 && errno == EINTR);
    }
}

static void enqueue_request_locked(RLiveJob *job)
{
    job->next = requests;
    requests = job;
    job->pending = LIVE_REQUEST;
    requests_pending = 1;
    notify_main();
}

static void queue_release(RTRelease *item)
{
    if (pool_started && pool_pid != getpid()) return;
    RTWorker *worker = item->origin;
    pthread_mutex_lock(&pool_mutex);
    RTRelease **head = worker ? &worker->releases : &main_releases;
    item->next = *head;
    *head = item;
    int notify = !worker && !item->next;
    if (worker) {
        worker->dirty = 1;
        wake_worker_locked(worker);
    }
    pthread_mutex_unlock(&pool_mutex);
    if (notify) notify_main();
}

/* Only crossing into the snapshot evaluator needs a graph. Direct waits
   always receive the adopted SEXP, even if this conversion fails. */
typedef struct { SEXP box; RTGraph *result; } RTBox;

static SEXP capture_box(void *data)
{
    RTBox *box = data;
    box->result = R_thread_capture_value(box->box);
    return R_NilValue;
}

static void snapshot_box(void *data)
{
    /* Only the dependent's wait should report a capture error. */
    R_tryCatchError(capture_box, data, NULL, NULL);
}

static void publish_box(RTTask *task)
{
    RTBox box = { .box = task->live->box };
    int ok = R_ToplevelExec(snapshot_box, &box);
    pthread_mutex_lock(&pool_mutex);
    task->result = box.result;
    if (ok && box.result) {
        for (RTLink *e = task->consumers; e; e = e->following) {
            RTTask *child = e->child;
            if (child->live || terminal(child->state)) continue;
            e->input->result = task->result;
            if (!--child->remaining) enqueue_locked(&ready, child);
        }
        dispatch_locked();
    } else {
        RTTask failed = { .error = "cannot capture shared-heap dependency" };
        for (RTLink *e = task->consumers; e; e = e->following) {
            RTTask *child = e->child;
            if (child->live || terminal(child->state)) continue;
            fail_dependency(child, &failed);
            finish_task_locked(child, RT_FAILED);
        }
    }
    pthread_mutex_unlock(&pool_mutex);
}

/* The session alone grants calls and releases their libraries. A worker
   parked for GC can still have return addresses inside an extension. */
attribute_hidden int R_live_dll_busy(DllInfo *dll)
{
    for (RTTask *task = all_tasks; task; task = task->next) {
        RLiveJob *job = task->live;
        if (!job || !job->call) continue;
        for (size_t i = 0; i < job->library_count; ++i)
            if (job->libraries[i] == dll) return 1;
    }
    return 0;
}

static void publish_live(RTTask *task)
{
    RLiveJob *job = task->live;
    R_live_adopt(job, job->box ? job->result : NULL);
    job->heap = NULL;
    if (job->box) {
        if (job->has_warnings) {
            SET_VECTOR_ELT(job->box, 1, CDR(job->result));
            job->result = CAR(job->result);
        }
        MARK_NOT_MUTABLE(job->result);
        SET_VECTOR_ELT(job->box, 0, job->result);
        SET_VECTOR_ELT(job->box, 2, ScalarLogical(job->visible));
    }
    /* Stop tracing the invocation. The future and any consumers now
       own the box, which can itself refer back to the future. */
    job->call = job->parent_box = job->dots = NULL;
    free(job->libraries);
    job->libraries = NULL;
    free(job->borrowed);
    job->borrowed = NULL;
    completed_requests += job->requests;
    completed_session_requests += job->session_requests;
    --R_live_jobs;
    pthread_mutex_lock(&pool_mutex);
    --publishing;
    finish_task_locked(task, task->outcome);
    /* Deliver through the ordinary resolver, including its root handoff
       and visibility rules. No result is readable before publication. */
    for (int i = 0; i < launched_workers; i++) {
        RTWorker *worker = &workers[i];
        if (worker->waiting_for == task) {
            enqueue_request_locked(worker->waiter);
            worker->waiting_for = NULL;
            worker->waiter = NULL;
        }
    }
    pthread_mutex_unlock(&pool_mutex);
}

static void reap_main(void)
{
    if (pool_started && pool_pid != getpid()) return;
    if (R_live_writer && !shutting_down) return;
    if (reaping) return;
    reaping = 1;
    R_live_service();
    /* No R API under pool_mutex. Release may itself enqueue an origin lease. */
    for (;;) {
        RTGraph *input = NULL, *result = NULL;
        RTTask *dead = NULL;
        RTTask *publish = NULL;
        RTTask *handoff = NULL;
        int processed = 0;
        RTRelease *release = NULL;
        pthread_mutex_lock(&pool_mutex);
        if (handoffs.head) {
            handoff = handoffs.head;
            dequeue_locked(&handoffs, handoff);
            if (handoff->outcome == RT_CANCELLED || !handoff->live->result ||
                (!handoff->handle && !handoff->consumers))
                handoff->live->box = NULL;
        } else if (main_releases) {
            release = main_releases;
            main_releases = release->next;
        } else if (reap_tasks) {
            processed = 1;
            RTTask *task = reap_tasks;
            reap_tasks = task->reap_next;
            task->reap_queued = 0;
            input = task->input;
            task->input = NULL;
            if (needs_snapshot(task)) publish = task;
            if (!task->handle && !task->consumers) {
                *task->previous = task->next;
                if (task->next) task->next->previous = task->previous;
                --live_tasks;
                dead = task;
                result = task->result;
            }
        } else publication_pending = 0;
        pthread_mutex_unlock(&pool_mutex);
        if (handoff) publish_live(handoff);
        else if (release) release->destroy(release);
        else if (processed) {
            if (publish) publish_box(publish);
            if (input) R_thread_graph_drop(input);
            if (result) R_thread_graph_drop(result);
            if (dead) {
                if (dead->live) drop_map(dead->live->map);
                free(dead->live);
                free(dead->error);
                free(dead);
            }
        } else break;
    }
    reaping = 0;
}

static void drain_notifications(void *unused)
{
    if (pool_started && pool_pid != getpid()) return;
    /* Leave the pipe readable until deferred lookups can be serviced. */
    if (R_live_writer) return;
    unsigned char bytes[256];
    (void) unused;
    if (notification_pipe[0] >= 0)
        while (read(notification_pipe[0], bytes, sizeof(bytes)) > 0) {}
    reap_main();
}

static int condition_wait(pthread_cond_t *condition)
{
    struct timespec until;
    clock_gettime(CLOCK_REALTIME, &until);
    until.tv_nsec += 100000000;
    if (until.tv_nsec >= 1000000000) {
        ++until.tv_sec;
        until.tv_nsec -= 1000000000;
    }
    return pthread_cond_timedwait(condition, &pool_mutex, &until);
}

static void finish_requests(RLiveJob **jobs, int count)
{
    pthread_mutex_lock(&pool_mutex);
    for (int i = 0; i < count; ++i) jobs[i]->pending = LIVE_IDLE;
    pthread_cond_broadcast(&live_wake);
    pthread_mutex_unlock(&pool_mutex);
}

/* Every chain must lead to a runnable producer or to publication.
   A queued task may need the very slot held by the caller. */
static int can_wait_locked(RTWorker *worker, RTTask *target)
{
    return target->live && (target->state == RT_PUBLISHING ||
        (target->state == RT_RUNNING && target->worker->started < worker->started));
}

static int defer_wait(RLiveJob *job)
{
    RTTask *target = R_thread_future(job->env);
    if (!target) return 0;
    RTTask *caller = job->task;
    RTWorker *worker = caller->worker;
    pthread_mutex_lock(&pool_mutex);
    int defer = !atomic_load(&caller->cancel) && can_wait_locked(worker, target);
    if (defer) {
        worker->waiting_for = target;
        worker->waiter = job;
        job->pending = LIVE_RESULT;
    }
    pthread_mutex_unlock(&pool_mutex);
    return defer;
}

attribute_hidden void R_live_service(void)
{
    if (R_live_writer) return;
    if (atomic_load_explicit(&publication_pending, memory_order_acquire) &&
        !reaping) reap_main();
    if (!atomic_load_explicit(&requests_pending, memory_order_acquire) ||
        servicing || pool_pid != getpid()) return;
    servicing = 1;
    pthread_mutex_lock(&pool_mutex);
    RLiveJob *list = requests;
    requests = NULL;
    requests_pending = 0;
    pthread_mutex_unlock(&pool_mutex);
    /* Each worker has at most one outstanding request. Waking the whole
       pool after every reply would send the first readers back to the
       queue while the session was still busy with the rest. */
    RLiveJob *done[RT_MAX_WORKERS];
    int count = 0;
    while (list) {
        RLiveJob *job = list;
        list = job->next;
        if (job->mode == LIVE_WAIT && defer_wait(job)) continue;
        if (!R_ToplevelExec(R_live_resolve, job))
            job->failure = "session could not resolve";
        /* The producer may still hold individual nodes of a published
           graph even after a subsequent write removes the binding. */
        if (job->mode == LIVE_DEFINE || job->mode == LIVE_SET ||
            job->mode == LIVE_PROMISE_RESULT || job->mode == LIVE_OPTIONS)
            joint_required = 1;
        done[count++] = job;
    }
    if (count) finish_requests(done, count);
    servicing = 0;
}

/* Only the worker changes its own permission, always under pool_mutex.
   A job can make any number of reads without acquiring another lock. */
static void start_lookups_locked(RTWorker *worker)
{
    worker->reading = 1;
    ++table_readers;
}

static void end_lookups_locked(RTWorker *worker)
{
    if (!worker->reading) return;
    worker->reading = 0;
    if (!--table_readers && !session_waiting) pthread_cond_signal(&main_wake);
}

/* A selector rechecks its list only after a new completion. All
   parked readers, including cancelled ones, must wait out a GC. */
static void park_locked(RLiveJob *job, int any)
{
    unsigned long before = completed_sequence;
    end_lookups_locked(((RTTask *)job->task)->worker);
    --live_readers;
    waiting_batches = 0;
    pthread_cond_signal(&main_wake);
    while (live_paused || (job->pending && (!any || before == completed_sequence)))
        pthread_cond_wait(&live_wake, &pool_mutex);
    ++live_readers;
}

attribute_hidden double R_live_time(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec * 1e-9;
}

attribute_hidden void R_live_request(RLiveJob *job)
{
    RTTask *task = job->task;
    RTWorker *worker = task->worker;
    /* Only futures expose per-job durations. Maps report counts. */
    double start = job->map ? 0 : R_live_time();
 retry:
    if (!worker->reading || !R_live_try_read(job, &worker->unmarked)) {
        pthread_mutex_lock(&pool_mutex);
        /* The session may have started waiting during this evaluation. */
        if (!worker->reading && session_waiting) {
            start_lookups_locked(worker);
            pthread_mutex_unlock(&pool_mutex);
            goto retry;
        }
        if (!shutting_down && !atomic_load(&task->cancel)) {
            ++job->session_requests;
            /* Only a blocking session wait may evaluate a map argument.
               A generic session checkpoint must never run that user code. */
            if (job->map && job->mode == LIVE_PROMISE) {
                job->pending = LIVE_MAP_DOT;
                worker->waiter = job;
            } else enqueue_request_locked(job);
            park_locked(job, 0);
        }
        pthread_mutex_unlock(&pool_mutex);
    }
    ++job->requests;
    if (!job->map) {
        double elapsed = R_live_time() - start;
        if (job->requests == 1) job->first_request_seconds = elapsed;
        job->request_seconds += elapsed;
    }
}

attribute_hidden int R_live_cancelled(RLiveJob *job)
{
    RTTask *task = job->task;
    RTWorker *worker = task->worker;
    if (atomic_load_explicit(&live_paused, memory_order_relaxed) ||
        (worker->reading && !atomic_load_explicit(&session_waiting, memory_order_relaxed))) {
        pthread_mutex_lock(&pool_mutex);
        end_lookups_locked(worker);
        if (live_paused) park_locked(job, 0);
        pthread_mutex_unlock(&pool_mutex);
    }
    return atomic_load(&task->cancel);
}

attribute_hidden void R_live_pause(RLivePause reason)
{
    /* A native callback may re-enter R and collect. Only its outermost
       exit can guarantee that no native pointer remains in use. */
    if (pause_depth) {
        ++pause_depth;
        return;
    }
    if (!R_live_jobs || pool_pid != getpid()) return;
    ++pause_depth;
    pause_reason = reason;
    double start = R_live_time();
    pthread_mutex_lock(&pool_mutex);
    live_paused = 1;
    while (live_readers) pthread_cond_wait(&main_wake, &pool_mutex);
    pthread_mutex_unlock(&pool_mutex);
    parked_at = R_live_time();
    park_seconds += parked_at - start;
}

attribute_hidden void R_live_resume(void)
{
    if (!pause_depth || --pause_depth) return;
    /* Attribute nested collections to the enclosing native call. Count
       the time to reach a checkpoint separately from the time parked. */
    double duration = R_live_time() - parked_at;
    if (pause_reason == LIVE_PAUSE_GC) gc_pause_seconds += duration;
    if (pause_reason == LIVE_PAUSE_NATIVE) {
        native_pause_seconds += duration;
        joint_required = R_live_jobs != 0;
    }
    pthread_mutex_lock(&pool_mutex);
    live_paused = 0;
    pthread_cond_broadcast(&live_wake);
    dispatch_locked();
    pthread_mutex_unlock(&pool_mutex);
}

static void end_binding_reads(void);

static void finish_idle_wait(void)
{
    pthread_mutex_lock(&pool_mutex);
    end_binding_reads();
    pthread_mutex_unlock(&pool_mutex);
}

/* Only the session changes these guards. No R code may run between
   entering select and returning this permission, even on SIGINT. */
attribute_hidden void R_thread_select_wait(int entering)
{
    if (!R_live_jobs || R_thread_native_parent || R_live_writer ||
        pause_depth || pool_pid != getpid()) return;
    if (entering) session_waiting = 1;
    else finish_idle_wait();
}

/* Called by a cooperating event loop on the session thread. The host
   must hold no writable R pointers and must return normally without
   calling R. Only the outer native frame can make that guarantee. */
attribute_hidden int R_thread_host_wait(void (*block)(void *), void *data)
{
    if (R_thread_worker || !R_thread_native_parent) return 0;
    if (pause_depth) {
        if (pause_depth != 1 || R_thread_native_parent->previous || R_live_writer)
            return 0;
        /* Let the workers read bindings from the moment they resume.
           Restore the pause and mark their borrowed values before the
           host can use any writable R pointer again. */
        session_waiting = 1;
        R_live_resume();
        block(data);
        R_live_pause(LIVE_PAUSE_NATIVE);
        finish_idle_wait();
    }
    else block(data);
    return 1;
}

/* An unaudited native writer can sever a path through a borrowed
   aggregate. A joint trace restores the invariant after promotion. */
attribute_hidden int R_live_prepare_gc(int old_generations)
{
    if (!old_generations && !pause_depth && !joint_required) return 0;
    R_live_pause(LIVE_PAUSE_GC);
    joint_required = 0;
    return 1;
}

/* Only the session adds or removes tasks, records handoffs and clears
   the pending call. It may inspect worker stacks only while paused. */
attribute_hidden void R_live_visit_roots(SEXP *list)
{
    if (pool_pid != getpid()) return;
    if (pause_depth) ++joint_collections;
    else ++young_collections;
    for (RTTask *task = all_tasks; task; task = task->next)
        if (task->live && task->live->call)
            R_live_mark_job(task->live, list, pause_depth != 0);
}

static void start_read_locked(RTTask *task)
{
    task->borrows_main = R_thread_graph_borrows_main(task->input);
    for (RTDependency *e = R_thread_dependencies(task->input); e; e = e->next)
        task->borrows_main |= R_thread_graph_borrows_main(e->result);
    readers += task->borrows_main;
}

/* The owner can redirect a buffer while every reader is either finished
   or parked here. Only an active reader checks the atomic request. The
   mutex orders all earlier reads before detachment and publishes the new
   addresses before resumption. Recheck the generation on partial failure. */
static void reader_checkpoint(void *data)
{
    RTTask *task = data;
    if (!task->borrows_main || !atomic_load_explicit(&detaching, memory_order_relaxed))
        return;
    pthread_mutex_lock(&pool_mutex);
    if (detaching) {
        --readers;
        pthread_cond_signal(&main_wake);
        while (detaching) pthread_cond_wait(&resume_readers, &pool_mutex);
        start_read_locked(task);
    }
    pthread_mutex_unlock(&pool_mutex);
}

static void quiesce(int all)
{
    if (pool_started && pool_pid != getpid()) return;
    /* Only shutdown requires every job to finish. An unaudited native
       call may write through a main-heap pointer. */
    if (!all && !R_thread_pinned_bytes()) return;
    pthread_mutex_lock(&pool_mutex);
    /* A job queued behind a busy worker has no live data pointers. Freeze
       dispatch while redirecting its buffers instead of waiting for a
       worker which might itself need the main thread to make progress. */
    detaching = !all;
    while (all ? outstanding > publishing : readers) {
        /* Do not pump R events here: an event may reenter this same native
           barrier. Cancel readers cooperatively on Ctrl-C, then let the
           ordinary main interpreter interrupt path deliver the condition. */
        if (R_interrupts_pending) {
            for (RTTask *task = all_tasks; task; task = task->next)
                if (!terminal(task->state) && (all || task->borrows_main))
                    cancel_task_locked(task);
        }
        condition_wait(&main_wake);
    }
    /* Shutdown also waits for idle collection. Worker views
       borrow for one job, so ordinary native entry needs no worker GC. */
    while (all) {
        int waiting = 0;
        for (int i = 0; i < RT_MAX_WORKERS; ++i) {
            if (workers[i].dirty || workers[i].releases) {
                workers[i].collect_requested = 1;
                wake_worker_locked(&workers[i]);
            }
            waiting |= workers[i].collect_requested;
        }
        if (!waiting) break;
        condition_wait(&main_wake);
    }
    pthread_mutex_unlock(&pool_mutex);
    reap_main();
    int ok = !R_thread_pinned_bytes() || R_thread_detach_inputs();
    pthread_mutex_lock(&pool_mutex);
    detaching = 0;
    pthread_cond_broadcast(&resume_readers);
    dispatch_locked();
    pthread_mutex_unlock(&pool_mutex);
    if (!ok) error("cannot detach shared thread input");
}

static void native_barrier(void) { quiesce(0); }

static void shutdown_pool(void)
{
    if (!pool_started || pool_pid != getpid()) return;
    pthread_mutex_lock(&pool_mutex);
    shutting_down = 1;
    /* quit() can run inside a native callback that never returns. Release
       parked workers so they can observe cancellation and exit. */
    live_paused = 0;
    while (requests) {
        requests->pending = LIVE_IDLE;
        requests = requests->next;
    }
    if (forcing_dot) forcing_dot->pending = LIVE_IDLE;
    requests_pending = 0;
    pthread_cond_broadcast(&live_wake);
    /* No queued dependency may wait on a handoff during shutdown. */
    for (RTTask *task = all_tasks; task; task = task->next)
        cancel_task_locked(task);
    dispatch_locked();
    pthread_mutex_unlock(&pool_mutex);
    quiesce(1);
}

static int cancellation_requested(void *data)
{
    RTTask *task = data;
    return atomic_load(&task->cancel);
}

/* Both loading the isolated libc and initializing its thread-local state
   must happen on the permanent pthread that will execute snapshot jobs. */
static int prepare_snapshot(RTWorker *worker)
{
    worker->handle = dlmopen(LM_ID_NEWLM, worker_library, RTLD_NOW | RTLD_LOCAL);
    if (!worker->handle) {
        snprintf(worker->error, sizeof(worker->error),
                 "cannot load isolated libR (check glibc namespace/TLS capacity): %s", dlerror());
        return 0;
    }
#define LOAD_WORKER(field, symbol) do { \
    *(void **)(&worker->field) = dlsym(worker->handle, symbol); \
    if (!worker->field) { \
        snprintf(worker->error, sizeof(worker->error), "missing %s: %s", \
                 symbol, dlerror()); \
        return 0; \
    } \
} while (0)
    LOAD_WORKER(initialize, "R_thread_worker_initialize");
    LOAD_WORKER(execute, "R_thread_worker_execute");
    LOAD_WORKER(collect, "R_thread_worker_collect");
#undef LOAD_WORKER
    RTStartup startup = { &environ, snapshot_environment, R_Home, R_TempDir,
                          reader_checkpoint };
    return worker->initialize(queue_release, worker, &startup,
                              worker->error, sizeof(worker->error));
}

/* A snapshot interpreter must initialize on its permanent pthread. Delay
   this step until its first task, even if the slot is busy on direct work. */
static int execute_snapshot(RTWorker *worker, RTTask *task)
{
    if (!worker->snapshot_state) {
        int ok = prepare_snapshot(worker);
        worker->snapshot_state = ok ? 1 : -1;
        if (!ok) return 0;
    }
    if (worker->snapshot_state < 0) {
        snprintf(worker->error, sizeof(worker->error), "snapshot interpreter unavailable");
        return 0;
    }
    return worker->execute(task->input, task->slice, &task->result,
                           &task->worker_copy_bytes, worker->error,
                           sizeof(worker->error), cancellation_requested, task);
}

static void *worker_main(void *data)
{
    RTWorker *worker = data;
    if (worker->bootstrap)
        worker->snapshot_state = prepare_snapshot(worker) ? 1 : -1;
    pthread_cond_init(&worker->wake, NULL);
    pthread_mutex_lock(&pool_mutex);
    worker->initialized = 1;
    pthread_cond_signal(&main_wake);
    for (;;) {
        if (worker->releases) {
            RTRelease *items = worker->releases;
            worker->releases = NULL;
            pthread_mutex_unlock(&pool_mutex);
            while (items) {
                RTRelease *next = items->next;
                items->destroy(items);
                items = next;
            }
            pthread_mutex_lock(&pool_mutex);
            continue;
        }
        if (worker->collect_requested) {
            worker->dirty = 0;
            pthread_mutex_unlock(&pool_mutex);
            worker->collect();
            pthread_mutex_lock(&pool_mutex);
            worker->collect_requested = 0;
            pthread_cond_signal(&main_wake);
            continue;
        }
        RTTask *task = detaching ? NULL : next_for_worker(worker);
        if (!task) {
            worker->idle = 1;
            if (worker->dirty) {
                if (condition_wait(&worker->wake) == ETIMEDOUT)
                    worker->collect_requested = 1;
            } else pthread_cond_wait(&worker->wake, &pool_mutex);
            worker->idle = 0;
            continue;
        }
        dequeue_locked(&ready, task);
        dispatch_locked();
        task->worker = worker;
        task->state = RT_RUNNING;
        if (cancellation_requested(task)) finish_task_locked(task, RT_CANCELLED);
        else {
            if (task->live) {
                worker->started = ++started_sequence;
                ++live_readers;
                if (session_waiting) start_lookups_locked(worker);
            }
            else start_read_locked(task);
            pthread_mutex_unlock(&pool_mutex);
            int ok = task->live ?
                R_live_execute(task->live, worker->error, sizeof(worker->error)) :
                execute_snapshot(worker, task);
            if (!ok) task->error = strdup(worker->error);
            task->result_shared_bytes = R_thread_graph_shared_bytes(task->result);
            task->result_snapshot_bytes = R_thread_graph_bytes(task->result);
            pthread_mutex_lock(&pool_mutex);
            if (task->live) {
                end_lookups_locked(worker);
                --live_readers;
            }
            else {
                readers -= task->borrows_main;
                worker->dirty = worker->snapshot_state > 0;
            }
            finish_task_locked(task, cancellation_requested(task) ? RT_CANCELLED :
                               ok ? RT_SUCCESS : RT_FAILED);
        }
        if (!waiting_batches) {
            pthread_mutex_unlock(&pool_mutex);
            notify_main();
            pthread_mutex_lock(&pool_mutex);
        }
    }
}

/* Fail closed: adding a primitive to upstream does not implicitly make it
 * available to a worker. The accepted primitives operate on the isolated
 * heap, or dispatch R code through this same gate. Process state, connections,
 * devices, package loading and debugging are excluded. The .Call and lazy
 * database entry points check the identity of each registered target.
 *
 * This is an initial compatibility policy, not a claim that every omitted
 * primitive is unsafe. Captured environments have locked bindings; the
 * operations that could undo those locks or change their parents are not
 * available until explicit environment ownership checks cover them. */
static const char * const thread_primitives[] = {
    "if", "while", "for", "repeat", "break", "next", "return", "function",
    "<-", "=", "<<-", "{", "(", "switch", ".Internal", ".Primitive",
    "call", "quote", "substitute", "missing", "nargs", "on.exit",
    "forceAndCall", "Recall", "delayedAssign", "as.function.default",
    "do.call", "eval", "expression", "withVisible", "invisible", "UseMethod", "NextMethod",
    "stop", "warning", "gettext", "ngettext", ".addCondHands",
    ".resetCondHands", ".signalCondition", ".dfltStop", ".dfltWarn",
    ".addRestart", ".getRestart", ".invokeRestart", ".addTryHandlers",
    "geterrmessage", "seterrmessage", "interruptsSuspended",
    "set.seed", "RNGkind", "sample", "sample2",
    "C_tryCatchHelper", "getOption",
    "threadWait", "threadWaitAny", "threadResolved", "threadStatus",
    "+", "-", "*", "/", "^", "%%", "%/%", "==", "!=", "<", "<=", ">=",
    "%*%", "crossprod", "tcrossprod",
    ">", "&", "|", "!", "&&", "||", ":", "~", "all", "any",
    ".subset", ".subset2", "[", "[[", "$", "[<-", "[[<-", "$<-",
    "...elt", "...length", "...names", "length", "length<-", "lengths",
    "c", "list", "vector", "complex", "matrix", "array", "diag", "row",
    "col", "unlist", "cbind", "rbind", "drop", "rep", "rep.int",
    "rep_len", "seq.int", "seq_len", "seq_along", "sequence",
    "oldClass", "oldClass<-", "class", ".class2", "class<-", "unclass",
    "names", "names<-", "dimnames", "dimnames<-", "dim", "dim<-",
    "attributes", "attributes<-", "attr", "attr<-", "levels<-",
    "all.names", "comment", "comment<-", "identical", "typeof",
    "assign", "list2env", "remove", "exists", "get", "get0", "mget",
    "as.environment", "pos.to.env",
    "duplicated", "unique", "anyDuplicated", "anyNA", "which",
    "which.min", "which.max", "pmin", "pmax", "match", "pmatch",
    "charmatch", "match.call", "split", "asplit", "lapply", "vapply",
    "mapply", "rapply", "islistfactor", "threadLapply",
    "round", "signif", "log", "log10", "log2", "abs", "floor", "ceiling",
    "sqrt", "sign", "trunc", "exp", "expm1", "log1p", "cos", "sin", "tan",
    "acos", "asin", "atan", "cosh", "sinh", "tanh", "acosh", "asinh",
    "atanh", "lgamma", "gamma", "digamma", "trigamma", "cospi", "sinpi",
    "tanpi", "atan2", "lbeta", "beta", "lchoose", "choose", "psigamma",
    "Re", "Im", "Mod", "Arg", "Conj", "sum", "min", "max", "prod", "mean",
    "range", "cumsum", "cumprod", "cummax", "cummin", "colSums",
    "colMeans", "rowSums", "rowMeans", "bincode", "tabulate", "findInterval",
    "as.character", "as.integer", "as.double", "as.numeric", "as.complex",
    "as.logical", "as.raw", "as.call", "storage.mode<-",
    "asCharacterFactor", "as.vector", "paste", "paste0", "nchar", "nzchar",
    "substr", "substr<-", "startsWith", "endsWith", "strrep", "strtoi",
    "strsplit", "grep", "grepl", "sub", "gsub", "regexpr", "gregexpr",
    "regexec", "tolower", "toupper", "chartr", "format", "format.info", "formatC",
    "basename", "dirname",
    "sprintf", "make.unique", "charToRaw", "rawToChar", "rawShift",
    "intToBits", "numToBits", "numToInts", "rawToBits", "packBits",
    "utf8ToInt", "intToUtf8", "validUTF8", "validEnc", "Encoding",
    "setEncoding", "enc2native", "enc2utf8", "str2lang", "str2expression",
    "is.null", "is.logical", "is.integer", "is.double", "is.complex",
    "is.character", "is.symbol", "is.name", "is.environment", "is.list",
    "is.pairlist", "is.expression", "is.raw", "is.object", "isS4",
    "is.numeric", "is.matrix", "is.array", "is.atomic", "is.recursive",
    "is.call", "is.language", "is.function", "is.single", "is.na",
    "is.nan", "is.finite", "is.infinite", "is.vector",
    "emptyenv", "baseenv", "environment<-",
    "sys.parent", "sys.call", "sys.frame", "sys.nframe", "sys.calls",
    "sys.frames", "sys.on.exit", "sys.parents", "sys.function",
    "parent.frame", "args", "formals", "body", "bodyCode", "environment",
    "environmentName", "new.env", "parent.env", "topenv",
    "lockEnvironment", "environmentIsLocked", "lockBinding",
    "bindingIsLocked", "makeActiveBinding", "bindingIsActive",
    "activeBindingFunction", "getBindingType", "delayedBindingExpression",
    "delayedBindingEnvironment", "forcedBindingExpression", "dotsExist",
    "getDotType", "dotDelayedExpression", "dotDelayedEnvironment",
    "dotForcedExpression", "dotsLength", "dotsNames", "dotsElt",
    "isNamespaceEnv", "getRegisteredNamespace", "isRegisteredNamespace",
    "getNamespaceValue", "::", ":::", "inherits", ".Call", ".External",
    ".External2", "lazyLoadDBfetch",
    "sort", "is.unsorted", "sorted_fpass", "psort", "qsort", "radixsort",
    "wrap_meta", "tryWrap", "deparse", "make.names",
    "order", "rank", "t.default", "aperm", "xtfrm", "shortRowNames",
    "copyDFattr", "bitwiseAnd", "bitwiseNot", "bitwiseOr", "bitwiseXor",
    "bitwiseShiftL", "bitwiseShiftR", "gc", "gcinfo", "gctorture",
    "gctorture2", "gc.time", "memory.profile", "Sys.getpid", "Sys.time"
};

static SEXP deny_primitive(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    error("primitive '%s' is not supported in a background interpreter",
          PRIMNAME(op));
}

/* Each worker has its own dispatch table. Patch this copy once at startup
   so both the serial and worker interpreters use the upstream evaluator. */
static void restrict_primitives(void)
{
    size_t n = sizeof(thread_primitives) / sizeof(thread_primitives[0]);
    for (FUNTAB *entry = R_FunTab; entry->name; entry++) {
        /* These primitives only dispatch to the distribution's LAPACK
           module, loaded from the worker's private R_HOME. */
        if (entry->cfun == do_lapack) continue;
        size_t i = 0;
        while (i < n && strcmp(entry->name, thread_primitives[i])) i++;
        if (i == n) entry->cfun = deny_primitive;
    }
}

static void quiet_console(const char *text, int len, int type)
{ (void) text; (void) len; (void) type; }

static void prepare_namespaces(void *unused)
{
    (void) unused;
    /* No user or site library may supply a DLL at trusted bootstrap. */
    SEXP paths = PROTECT(lang3(install(".libPaths"), install(".Library"), R_FalseValue));
    eval(paths, R_BaseNamespace);
    SEXP stats = PROTECT(R_FindNamespace(mkString("stats")));
    R_thread_register_loaders(R_BaseEnv);
    R_thread_register_loaders(stats);
    R_thread_register_loaders(findVarInFrame(R_NamespaceRegistry, install("utils")));
    R_thread_init_calls(stats);
    UNPROTECT(2);
    R_thread_freeze_bootstrap();
}

/* A new glibc link map has its own locale and environ variable but may
   initially reference the host's environment array. Replace the array and
   strings from a stable copy made by the session thread. */
static int private_environment(const RTStartup *startup)
{
    if (&environ == startup->environment) return 0;
    char **source = startup->source;
    size_t n = 0;
    while (source[n]) n++;
    char **copy = calloc(n + 1, sizeof(*copy));
    if (!copy) return 0;
    for (size_t i = 0; i < n; i++) {
        copy[i] = strdup(source[i]);
        if (!copy[i]) return 0;
    }
    environ = copy;
    /* Keep temporary files below the session directory removed on exit. */
    return !setenv("R_HOME", startup->home, 1) &&
           !setenv("TMPDIR", startup->tempdir, 1) &&
           !setenv("R_DEFAULT_PACKAGES", "NULL", 1) &&
           !setenv("R_ENABLE_JIT", "0", 1);
}

/* Called through dlsym from the worker's permanent pthread. */
attribute_visible int R_thread_worker_initialize(RTEnqueue enqueue, void *origin,
                                                 const RTStartup *startup,
                                                 char *message, size_t capacity)
{
    if (!private_environment(startup)) {
        snprintf(message, capacity, "cannot isolate worker environment");
        return 0;
    }
    snprintf(message, capacity, "worker R initialization failed");
    char *argv[] = {"R-native-thread", "--vanilla", "--silent", "--no-readline",
                    "--no-save", "--no-restore", NULL};
    R_SignalHandlers = 0;
    if (Rf_initialize_R(6, argv) < 0) return 0;
    pthread_attr_t attr;
    void *stack;
    size_t size;
    if (pthread_getattr_np(pthread_self(), &attr)) return 0;
    if (pthread_attr_getstack(&attr, &stack, &size)) {
        pthread_attr_destroy(&attr);
        return 0;
    }
    pthread_attr_destroy(&attr);
    R_CStackStart = (uintptr_t) stack + size;
    R_CStackLimit = (uintptr_t) (size * 0.9);
    R_Interactive = FALSE;
    R_Outputfile = R_Consolefile = NULL;
    ptr_R_WriteConsole = NULL;
    ptr_R_WriteConsoleEx = quiet_console;
    setup_Rmainloop();
    /* Load only the trusted distribution before enabling the effect policy. */
    if (!R_ToplevelExec(prepare_namespaces, NULL)) {
        snprintf(message, capacity, "%s", R_curErrorBuf());
        return 0;
    }
    R_thread_bridge_init(enqueue, origin);
    worker_checkpoint = startup->checkpoint;
    restrict_primitives();
    R_thread_worker = 1;
    return 1;
}

typedef struct {
    RTGraph *input, *result;
    RTSlice slice;
    char *message;
    size_t capacity;
    int error;
} RTExecution;

static void execute_task(void *data)
{
    RTExecution *run = data;
    SEXP expr, env;
    PROTECT(R_thread_begin_task());
    R_thread_restore_task(run->input, run->slice, &expr, &env);
    PROTECT(expr);
    PROTECT(env);
    SEXP wrapper = PROTECT(eval(install(".thread_eval"), R_BaseNamespace));
    SEXP call = PROTECT(lang2(wrapper, expr));
    SEXP outcome = PROTECT(eval(call, env));
    SEXP failure = VECTOR_ELT(outcome, 0);
    run->error = failure != R_NilValue;
    if (run->error)
        snprintf(run->message, run->capacity, "%s",
                 translateChar(STRING_ELT(failure, 0)));
    run->result = R_thread_capture_value(VECTOR_ELT(outcome, 1));
    UNPROTECT(6);
}

attribute_visible int R_thread_worker_execute(RTGraph *input, RTSlice slice,
        RTGraph **result, size_t *copy_bytes, char *message, size_t capacity,
        int (*cancel)(void *), void *cancel_data)
{
    RTExecution run = {input, NULL, slice, message, capacity, 0};
    R_thread_reset_rng();
    worker_cancelled = cancel;
    worker_cancel_data = cancel_data;
    int show = R_ShowErrorMessages;
    R_ShowErrorMessages = 0;
    Rboolean ok = R_ToplevelExec(execute_task, &run);
    R_thread_pointer_owner = NULL;
    *copy_bytes = R_thread_end_task();
    if (!ok)
        snprintf(message, capacity, "%s", R_curErrorBuf());
    /* A job can change these settings even when it leaves by a jump.
       Reset before the next job or an idle collection can observe them. */
    R_thread_reset_errors();
    R_thread_reset_gc();
    R_ShowErrorMessages = show;
    worker_cancelled = NULL;
    worker_cancel_data = NULL;
    *result = run.result;
    return ok && !run.error;
}

attribute_visible void R_thread_worker_collect(void) { R_gc(); }

/* A thread may be busy on a direct job when the first snapshot arrives.
   Copy the process environment once so a later bootstrap does not race
   the owner's setenv() or unsetenv(). */
static void save_environment(void)
{
    size_t n = 0, bytes = 0;
    while (environ[n]) bytes += strlen(environ[n++]) + 1;
    snapshot_environment = malloc((n + 1) * sizeof(char *) + bytes);
    if (!snapshot_environment) error("cannot save native thread environment");
    char *p = (char *)(snapshot_environment + n + 1);
    for (size_t i = 0; i < n; i++) {
        size_t len = strlen(environ[i]) + 1;
        snapshot_environment[i] = memcpy(p, environ[i], len);
        p += len;
    }
    snapshot_environment[n] = NULL;
}

static void grow_pool(int count, int snapshot)
{
    /* Workers inherit a blocked asynchronous mask. Keep synchronous
       faults unblocked. Only the main thread handles signals for R. */
    sigset_t blocked, previous;
    sigfillset(&blocked);
    sigdelset(&blocked, SIGSEGV);
    sigdelset(&blocked, SIGBUS);
    sigdelset(&blocked, SIGILL);
    sigdelset(&blocked, SIGFPE);
    sigdelset(&blocked, SIGABRT);
    sigdelset(&blocked, SIGTRAP);
    int status = pthread_sigmask(SIG_BLOCK, &blocked, &previous);
    if (status) error("cannot isolate worker signals: %s", strerror(status));

    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setstacksize(&attr, 16 * 1024 * 1024);
    pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
    int first = launched_workers;
    for (; launched_workers < count; ++launched_workers) {
        RTWorker *worker = &workers[launched_workers];
        worker->index = RT_MAX_WORKERS;
        worker->bootstrap = snapshot;
        status = pthread_create(&worker->thread, &attr, worker_main, worker);
        if (status) break;
    }
    pthread_attr_destroy(&attr);
    pthread_sigmask(SIG_SETMASK, &previous, NULL);

    /* Put any slots without loader capacity at the end. Those pthreads
       remain usable for direct closure calls at the full requested width. */
    pthread_mutex_lock(&pool_mutex);
    int available = first;
    for (int i = first; i < launched_workers; ++i) {
        RTWorker *worker = &workers[i];
        while (!worker->initialized) pthread_cond_wait(&main_wake, &pool_mutex);
        if (worker->snapshot_state >= 0) worker->index = available++;
        else if (!snapshot_error[0]) strcpy(snapshot_error, worker->error);
    }
    worker_count = available;
    if (snapshot) snapshot_count = available;
    for (int i = first; i < launched_workers; ++i)
        if (workers[i].snapshot_state < 0) workers[i].index = available++;
    pthread_mutex_unlock(&pool_mutex);
    if (status) error("cannot create native thread: %s", strerror(status));
}

static void initialize_pool(int count, int snapshot)
{
    if (R_thread_worker) error("nested background submission is not supported; use then()");
    if (R_thread_custom_connections)
        error("close custom native connections before starting background evaluation");
    if (R_thread_custom_allocations)
        error("release custom-allocated R vectors before starting background evaluation");
    if (pool_started && pool_pid != getpid())
        error("a native thread pool cannot be reused after fork");
    if (shutting_down) error("the native thread pool is shutting down");
    if (!pool_started) {
        Dl_info info;
        if (!dladdr((void *) R_thread_worker_initialize, &info) || !info.dli_fname)
            error("cannot locate libR for native threads");
        worker_library = strdup(info.dli_fname);
        if (!worker_library) error("cannot allocate native thread pool");
        if (pipe2(notification_pipe, O_CLOEXEC | O_NONBLOCK)) {
            free(worker_library);
            worker_library = NULL;
            error("cannot create native thread notification pipe");
        }
        future_tag = install("native_thread_future");
        events_tag = install("native_thread_events");
        R_thread_bridge_init(queue_release, NULL);
        R_thread_trust_finalizer(future_finalizer);
        R_thread_completion_handler = drain_notifications;
        addInputHandler(R_InputHandlers, notification_pipe[0], drain_notifications, XActivity);
        R_thread_main_native_barrier = native_barrier;
        R_thread_prepare_exit = shutdown_pool;
        R_live_init_evaluator();
        R_check_matrix_data();
        R_regex_mark_bytes(0);
        R_regex_mark_bytes(1);
        pool_pid = getpid();
        pool_started = 1;
    }
    /* Growing the pool through an event subscription or a direct
       submission must also unblock already queued snapshot work. */
    if (!snapshot && count > pool_limit && count > snapshot_count && !snapshot_error[0]) {
        pthread_mutex_lock(&pool_mutex);
        snapshot = pending_snapshots > 0;
        pthread_mutex_unlock(&pool_mutex);
    }
    if (snapshot && !snapshot_environment) save_environment();
    if (count > launched_workers && !(snapshot && snapshot_error[0]))
        grow_pool(count, snapshot);
    if (snapshot && snapshot_error[0] && count > snapshot_count)
        error("cannot initialize %d native threads (%d available): %s",
              count, snapshot_count, snapshot_error);
    if (pool_limit != count || (snapshot && count > snapshot_count)) {
        pthread_mutex_lock(&pool_mutex);
        if (count > worker_count) worker_count = count;
        if (snapshot && count > snapshot_count) snapshot_count = count;
        pool_limit = count;
        dispatch_locked();
        pthread_mutex_unlock(&pool_mutex);
    }
}

static void check_future_process(void)
{
    if (pool_started && pool_pid != getpid())
        error("a native thread future cannot be reused after fork");
}

attribute_hidden RTTask *R_thread_future(SEXP future)
{
    if (!pool_started || TYPEOF(future) != EXTPTRSXP ||
        R_ExternalPtrTag(future) != future_tag) return NULL;
    return R_ExternalPtrAddr(future);
}

/* A snapshot may be submitted after a direct parent has published.
   Its handle is still protected by the capture. Keep the boxes needed
   for conversion together for the lifetime of this input graph. */
attribute_hidden SEXP R_thread_hold_results(RTDependency *inputs)
{
    PROTECT_INDEX index;
    SEXP boxes;
    PROTECT_WITH_INDEX(boxes = R_NilValue, &index);
    for (RTDependency *d = inputs; d; d = d->next) {
        RTTask *parent = d->parent;
        if (parent->live && parent->live->box && !parent->result)
            REPROTECT(boxes = CONS(parent->live->box, boxes), index);
    }
    if (boxes != R_NilValue) R_PreserveObject(boxes);
    UNPROTECT(1);
    return boxes == R_NilValue ? NULL : boxes;
}

static RTTask *future_task(SEXP future)
{
    RTTask *task = R_thread_future(future);
    if (!task) error("expected a live native thread future");
    return task;
}

static RTTask *get_future(SEXP future)
{
    check_future_process();
    return future_task(future);
}

static void drop_handle_locked(RTTask *task)
{
    task->handle = 0;
    if (!terminal(task->state) && !task->consumers)
        cancel_task_locked(task);
    schedule_reap_locked(task);
}

static void future_finalizer(SEXP future)
{
    RTTask *task = R_ExternalPtrAddr(future);
    if (!task) return;
    if (pool_started && pool_pid != getpid()) {
        R_ClearExternalPtr(future);
        return;
    }
    pthread_mutex_lock(&pool_mutex);
    /* The set holds the future while reachable. If both become garbage
       together, either finalizer can run first. */
    while (task->watches) recycle_watch_locked(task->watches, terminal(task->state));
    if (task->event_fd >= 0) {
        close(task->event_fd);
        task->event_fd = -1;
    }
    drop_handle_locked(task);
    pthread_mutex_unlock(&pool_mutex);
    R_ClearExternalPtr(future);
    notify_main();
}

static SEXP new_future(void)
{
    SEXP klass = PROTECT(mkString("thread_future"));
    SEXP future = PROTECT(R_MakeExternalPtr(NULL, future_tag, R_NilValue));
    /* This pointer has never escaped. Initialize the class bit before
       classgets so creating a handle need not park existing readers. */
    future->sxpinfo.obj = 1;
    classgets(future, klass);
    R_RegisterCFinalizerEx(future, future_finalizer, TRUE);
    UNPROTECT(2);
    return future;
}

/* Do not force a delayed binding or invoke an active binding just to
   decide whether a bare name designates a zero-argument closure. */
static SEXP named_closure(SEXP expr, SEXP env)
{
    if (TYPEOF(expr) != SYMSXP || DDVAL(expr)) return R_NilValue;
    for (; env != R_EmptyEnv; env = ENCLOS(env)) {
        if (OBJECT(env)) break;
        R_BindingType_t kind = R_GetBindingType(expr, env);
        if (kind == R_BindingTypeUnbound) continue;
        if (kind != R_BindingTypeValue && kind != R_BindingTypeForced) break;
        SEXP value = R_findVarInFrame(env, expr);
        if (TYPEOF(value) == PROMSXP) value = PRVALUE(value);
        if (TYPEOF(value) == CLOSXP) return value;
        break;
    }
    return R_NilValue;
}

/* Direct workers share the next input index. Each has a separate
   result box rooted in parts until the session collects it. */
typedef struct {
    SEXP call, args, parts, dots;
    R_xlen_t length, size;
    struct RLiveMap *cursor;
    int submitted, slot;
    RTTask *tasks[RT_MAX_BATCHES];
} RTMap;

static SEXP submit_call(SEXP fun, SEXP values, RTTask *parent, RTMap *map)
{
    if (TYPEOF(fun) != CLOSXP && TYPEOF(fun) != BUILTINSXP)
        error("expected a closure or builtin for background evaluation");
    if (R_live_writer)
        error("cannot share values during an in-place replacement");
    if (!map) {
        initialize_pool(R_thread_width(), 0);
        reap_main();
    }
    SEXP future = PROTECT(map ? R_NilValue : new_future());
    SEXP names = PROTECT(getAttrib(values, R_NamesSymbol));
    SEXP call = PROTECT(LCONS(fun, allocList(length(values) + (parent != NULL))));
    SEXP p = parent ? CDDR(call) : CDR(call);
    for (int i = 0; i < length(values); i++, p = CDR(p)) {
        SEXP value = VECTOR_ELT(values, i);
        MARK_NOT_MUTABLE(value);
        SETCAR(p, value);
        if (names != R_NilValue && LENGTH(STRING_ELT(names, i)))
            SET_TAG(p, installTrChar(STRING_ELT(names, i)));
    }
    /* Allocate the bookkeeping on this side. Returning an argument then
       needs no pages from the worker, even for a reference object. */
    SEXP box = PROTECT(allocVector(VECSXP, 3));
    if (map) SET_VECTOR_ELT(map->parts, map->slot, box);
    else R_SetExternalPtrProtected(future, box);
    RTTask *task = calloc(1, sizeof(*task) + (parent ? sizeof(RTLink) : 0));
    RLiveJob *job = calloc(1, sizeof(*job));
    if (!task || !job) {
        free(task);
        free(job);
        error("cannot allocate shared-heap task");
    }
    task->live = job;
    if (parent) {
        /* The first argument is available only after successful adoption. */
        task->predecessor.parent = parent;
        job->parent_box = parent->live->box;
    }
    job->task = task;
    job->call = call;
    job->box = box;
    job->forcing = R_NilValue;
    job->dots = map ? map->dots : NULL;
    job->expressions = R_Expressions;
    job->partial_args = R_warn_partial_match_args;
    job->partial_dollar = R_warn_partial_match_dollar;
    job->partial_attr = R_warn_partial_match_attr;
    job->matprod = R_Matprod;
    job->pcre_limit = R_PCRE_limit_recursion;
    strcpy(job->outdec, OutDec);
    task->shared = task->handle = 1;
    task->event_fd = -1;
    atomic_init(&task->cancel, 0);
    if (map) {
        /* Make the runners runnable together once the session can wait. */
        job->map = map->cursor;
        ++job->map->refs;
        task->remaining = 1;
        map->tasks[map->slot] = task;
        if (map->slot == map->submitted) ++map->submitted;
    } else R_SetExternalPtrAddr(future, task);
    ++R_live_jobs;
    /* The outer native scope may have started with no direct jobs.
       Close admission before queueing its first one. Only leaving
       that scope can guarantee its writable pointers are gone. */
    if (R_thread_native_parent && !pause_depth) R_live_pause(LIVE_PAUSE_NATIVE);
    pthread_mutex_lock(&pool_mutex);
    task->previous = &all_tasks;
    task->next = all_tasks;
    if (all_tasks) all_tasks->previous = &task->next;
    all_tasks = task;
    ++live_tasks;
    ++outstanding;
    schedule_task_locked(task);
    pthread_mutex_unlock(&pool_mutex);
    UNPROTECT(4);
    return future;
}

static SEXP submit(SEXP expr, SEXP env, int shared, SEXP values, RTMap *map)
{
    if (TYPEOF(env) != ENVSXP) error("'envir' must be an environment");
    if (shared && R_live_writer)
        error("cannot share values during an in-place replacement");
    R_xlen_t n = map ? map->length : 0;
    R_xlen_t size = map ? map->size : 0;
    int count = map ? LENGTH(map->parts) : 1;
    RTTask *single, **tasks = map ? map->tasks : &single;
    /* The embedding host may be running this R expression inside .Call.
       Its native frame can retain or write pointers after submission.
       Snapshot these inputs before returning control to that frame. */
    if (R_thread_native_parent) shared = 0;
    initialize_pool(R_thread_width(), 1);
    reap_main();
    /* Allocate all R objects before publication; a GC error cannot leave an
       inaccessible live task. The bridge cleans up failed capture itself. */
    SEXP future = PROTECT(map ? R_NilValue : new_future());
    RTGraph *input = R_thread_capture(expr, env, shared, values);
    size_t bytes = sizeof(RTTask);
    for (RTDependency *d = R_thread_dependencies(input); d; d = d->next)
        bytes += sizeof(RTLink);
    for (int i = 0; i < count; i++) {
        tasks[i] = calloc(1, bytes);
        if (!tasks[i]) {
            for (int j = 0; j < i; j++) free(tasks[j]);
            R_thread_graph_drop(input);
            reap_main();
            error("cannot allocate native thread task");
        }
    }
    for (int i = 0; i < count; i++) {
        RTTask *task = tasks[i];
        if (i) R_thread_graph_retain(input);
        task->input = input;
        task->input_shared_bytes = R_thread_graph_shared_bytes(input);
        task->input_snapshot_bytes = R_thread_graph_bytes(input);
        task->slice.offset = i * size;
        task->slice.count = i + 1 == count ? n - i * size : size;
        task->shared = shared;
        task->handle = 1;
        task->event_fd = -1;
        atomic_init(&task->cancel, 0);
    }
    if (map) map->submitted = count;
    else R_SetExternalPtrAddr(future, single);
    int failed = 0;
    pthread_mutex_lock(&pool_mutex);
    for (int i = 0; i < count; i++) {
        RTTask *task = tasks[i];
        task->previous = &all_tasks;
        task->next = all_tasks;
        if (all_tasks) all_tasks->previous = &task->next;
        all_tasks = task;
        ++live_tasks;
        ++outstanding;
        ++pending_snapshots;
        schedule_task_locked(task);
        failed |= task->dependency_failed;
    }
    pthread_mutex_unlock(&pool_mutex);
    if (failed) notify_main();
    UNPROTECT(1);
    return future;
}

/* Select the evaluator once, before submission. An error must never
   re-execute the expression as a snapshot. */
static int direct_evaluation(void)
{
    SEXP mode = GetOption1(install("threads.direct"));
    if (mode == R_NilValue) return 1;
    if (TYPEOF(mode) != LGLSXP || XLENGTH(mode) != 1 ||
        LOGICAL_ELT(mode, 0) == NA_LOGICAL)
        error("options(threads.direct=) must be TRUE or FALSE");
    return LOGICAL_ELT(mode, 0);
}

static SEXP run_map(void *);
static void release_map(void *);

SEXP attribute_hidden do_thread_background(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    if (PRIMVAL(op)) {
        R_xlen_t n = isVector(CADDR(args)) ? xlength(CADDR(args)) : 0;
        if (!n) error("invalid native thread map");
        int width = R_thread_width();
        /* Only the isolated evaluator needs fixed input slices. */
        R_xlen_t size = direct_evaluation() ? 0 : 1 + (n - 1) / (4 * width);
        int count = size ? 1 + (n - 1) / size : (n < width ? (int)n : width);
        RTMap map = { .call = call, .args = args, .length = n, .size = size };
        map.parts = PROTECT(allocVector(VECSXP, count));
        SEXP result = PROTECT(R_ExecWithCleanup(run_map, &map, release_map, &map));
        reap_main();
        UNPROTECT(2);
        return result;
    }
    SEXP shared = CADDR(args);
    if (TYPEOF(shared) != LGLSXP || XLENGTH(shared) != 1 ||
        LOGICAL_ELT(shared, 0) == NA_LOGICAL)
        error("'shared' must be TRUE or FALSE");
    SEXP expr = CAR(args), env = CADR(args), values = CADDDR(args);
    if (TYPEOF(env) != ENVSXP) error("'envir' must be an environment");
    SEXP fun = PROTECT(length(values) ? eval(expr, env) : named_closure(expr, env));
    if (length(values) || fun != R_NilValue) {
        if (!LOGICAL_ELT(shared, 0)) error("a closure invocation requires shared = TRUE");
        SEXP result = submit_call(fun, values, NULL, NULL);
        UNPROTECT(1);
        return result;
    }
    UNPROTECT(1);
    if (LOGICAL_ELT(shared, 0) && direct_evaluation()) {
        /* applyClosure creates a private frame with this lexical parent.
           No names in the body have to be collected or resolved here. */
        SEXP closure = PROTECT(mkCLOSXP(R_NilValue, expr, env));
        SEXP result = submit_call(closure, values, NULL, NULL);
        UNPROTECT(1);
        return result;
    }
    return submit(expr, env, LOGICAL_ELT(shared, 0), R_NilValue, NULL);
}

SEXP attribute_hidden do_thread_then(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    RTTask *dependency = get_future(CAR(args));
    if (dependency->live) {
        SEXP values = PROTECT(eval(CADDDR(CDR(args)), CADDR(args)));
        SEXP result = submit_call(CADDDR(args), values, dependency, NULL);
        UNPROTECT(1);
        return result;
    }
    return submit(CADR(args), CADDR(args), dependency->shared, R_NilValue, NULL);
}

static SEXP thread_value(SEXP box)
{
    /* Restore visibility last, including after a reentrant warning handler. */
    R_Visible = LOGICAL_ELT(VECTOR_ELT(box, 2), 0) == TRUE;
    return VECTOR_ELT(box, 0);
}

static SEXP task_status(RTState state, int name)
{
    static const char *const names[] =
        {"queued", "running", "running", "succeeded", "failed", "cancelled"};
    return name ? mkString(names[state]) : ScalarLogical(terminal(state));
}

/* Eligible dynamic waits have already parked in defer_wait. Never block
   the session or run a warning handler while serving this request. */
attribute_hidden SEXP R_live_future_value(RLiveJob *job)
{
    SEXP future = job->env;
    RTTask *task = R_thread_future(future);
    if (!task) {
        job->failure = "expected a live native thread future";
        return R_NilValue;
    }
    pthread_mutex_lock(&pool_mutex);
    RTState state = task->state;
    pthread_mutex_unlock(&pool_mutex);
    if (job->mode != LIVE_WAIT) return task_status(state, job->mode == LIVE_STATUS);
    if (!terminal(state)) job->failure = "unresolved future must be an earlier running direct job, use then()";
    else if (state != RT_SUCCESS) job->failure = task_error(task);
    else {
        SEXP box = task->live ? task->live->box : R_ExternalPtrProtected(future);
        if (box == R_NilValue)
            job->failure = "wait for the snapshot result in the session before reading it in a worker";
        else {
            job->visible = LOGICAL_ELT(VECTOR_ELT(box, 2), 0) == TRUE;
            return VECTOR_ELT(box, 0);
        }
    }
    return R_NilValue;
}

static SEXP force_map_dot(void *);
static void release_map_dot(void *);

/* With pool_mutex held, close admission. A worker returns permission
   at its next checkpoint, on parking or when it finishes. */
static void end_binding_reads(void)
{
    session_waiting = 0;
    while (table_readers) pthread_cond_wait(&main_wake, &pool_mutex);
    /* All table reads must finish before changing a shared header.
       This includes completed batches still awaiting publication. */
    for (int i = 0; i < launched_workers; ++i) {
        RTWorker *worker = &workers[i];
        for (RLiveJob *job = worker->unmarked; job; job = job->unmarked_next)
            for (size_t j = 0; j < job->slots; ++j)
                if (job->borrowed[j]) MARK_NOT_MUTABLE(job->borrowed[j]);
        worker->unmarked = NULL;
    }
}

/* The native caller may hold a writable pointer until its callback
   returns. A future can depend on a parked reader even indirectly. */
static void wait_for_progress(int batches)
{
    if (forcing_dot) {
        pthread_mutex_unlock(&pool_mutex);
        error("cannot block while evaluating a parallel map argument");
    }
    if (R_live_writer) {
        pthread_mutex_unlock(&pool_mutex);
        error("cannot block during an in-place replacement");
    }
    if (reaping && publication_pending) {
        pthread_mutex_unlock(&pool_mutex);
        error("cannot block during publication of a background result");
    }
    if (live_paused && R_thread_native_parent && !publication_pending) {
        pthread_mutex_unlock(&pool_mutex);
        error("cannot block inside a native callback while shared-heap workers are paused");
    }
    /* A warning handler can wait for new work while every slot is
       parked on arguments of the enclosing map. Service those requests
       here too. Cancellation removes the waiter before the map exits. */
    for (int i = 0; i < launched_workers; i++) {
        RTWorker *worker = &workers[i];
        RLiveJob *job = worker->waiter;
        if (!job || job->pending != LIVE_MAP_DOT) continue;
        worker->waiter = NULL;
        job->pending = LIVE_REQUEST;
        pthread_mutex_unlock(&pool_mutex);
        R_ExecWithCleanup(force_map_dot, job, release_map_dot, job);
        R_CheckUserInterrupt();
        return;
    }
    if (!requests && !publication_pending) {
        waiting_batches = batches;
        session_waiting = 1;
        do {
            condition_wait(&main_wake);
            /* An idle interrupt poll need not interrupt a read. Hand
               control back for an interrupt, event hook or time limit. */
        } while (waiting_batches && !R_interrupts_pending && !ptr_R_ProcessEvents &&
                 !R_thread_has_polled_events() && cpuLimit <= 0 && elapsedLimit <= 0);
        waiting_batches = 0;
        end_binding_reads();
    }
    pthread_mutex_unlock(&pool_mutex);
    R_CheckUserInterrupt();
    R_live_service();
}

/* Called with a terminal task held by either a future or a map.
   Only a public future has to cache a reconstructed snapshot. */
static SEXP read_result(SEXP call, RTTask *task, SEXP future)
{
    RTState state = task->state;
    if (state == RT_CANCELLED || (task->live ? !task->live->box : !task->result)) {
        SEXP condition;
        if (state == RT_CANCELLED)
            condition = PROTECT(R_makeErrorCondition(call, "thread_error", "thread_cancelled",
                                  0, "background evaluation was cancelled"));
        else if (task->live && task->live->map)
            condition = PROTECT(R_makeErrorCondition(call, "thread_error", NULL,
                                  0, "%s", task_error(task)));
        else {
            const char *kind = task->dependency_failed ? "thread_dependency_error" : NULL;
            condition = PROTECT(R_makeErrorCondition(call, "thread_error", kind,
                                  0, "background evaluation failed: %s", task_error(task)));
        }
        R_signalErrorCondition(condition, call);
    }
    SEXP box = task->live ? task->live->box :
        future == R_NilValue ? R_NilValue : R_ExternalPtrProtected(future);
    if (box == R_NilValue) {
        box = PROTECT(R_thread_restore_value(task->result));
        if (future != R_NilValue) R_SetExternalPtrProtected(future, box);
    } else PROTECT(box);
    /* Cache first. A warning handler can wait on this same future or
       leave by a nonlocal exit, including under options(warn = 2). */
    if (VECTOR_ELT(box, 1) != R_NilValue) {
        SEXP warnings = PROTECT(VECTOR_ELT(box, 1));
        SET_VECTOR_ELT(box, 1, R_NilValue);
        for (R_xlen_t i = 0; i < XLENGTH(warnings); i++)
            R_signalWarningCondition(VECTOR_ELT(warnings, i));
        UNPROTECT(1);
    }
    if (state == RT_FAILED) {
        SEXP value = VECTOR_ELT(box, 0);
        if (XLENGTH(value) > 1 && isLanguage(VECTOR_ELT(value, 1)))
            call = VECTOR_ELT(value, 1);
        R_signalErrorCondition(value, call);
    }
    SEXP value = thread_value(box);
    UNPROTECT(1);
    return value;
}

SEXP attribute_hidden do_thread_wait(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    SEXP future = CAR(args);
    if (R_thread_worker) {
        SEXP box;
        R_thread_captured_future(future, &box);
        return thread_value(box);
    }
    RTTask *task = get_future(future);
    pthread_mutex_lock(&pool_mutex);
    while (!terminal(task->state)) {
        wait_for_progress(0);
        pthread_mutex_lock(&pool_mutex);
    }
    pthread_mutex_unlock(&pool_mutex);
    reap_main();
    return read_result(call, task, future);
}

SEXP attribute_hidden do_thread_status(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    if (R_thread_worker) {
        R_thread_captured_future(CAR(args), NULL);
        return PRIMVAL(op) == 0 ? R_TrueValue : mkString("succeeded");
    }
    RTTask *task = get_future(CAR(args));
    reap_main();
    pthread_mutex_lock(&pool_mutex);
    RTState state = task->state;
    pthread_mutex_unlock(&pool_mutex);
    return task_status(state, PRIMVAL(op));
}

SEXP attribute_hidden do_thread_cancel(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    RTTask *task = get_future(CAR(args));
    pthread_mutex_lock(&pool_mutex);
    int pending = task->state < RT_PUBLISHING;
    if (pending) cancel_task_locked(task);
    pthread_mutex_unlock(&pool_mutex);
    if (pending) {
        if (publication_pending) reap_main();
        notify_main();
    }
    return ScalarLogical(pending);
}

static SEXP force_map_dot(void *data)
{
    RLiveJob *job = data;
    forcing_dot = job;
    for (SEXP p = job->dots; p != R_MissingArg && p != R_NilValue; p = CDR(p))
        if (CAR(p) == job->env) {
            /* The promise itself remembers the caller and caches the
               value, including for other batches and returned closures. */
            eval(job->env, R_GlobalEnv);
            break;
        }
    R_live_resolve(job);
    return R_NilValue;
}

static void release_map_dot(void *data)
{
    RLiveJob *job = data;
    if (!job->value && !job->failure)
        job->failure = "interrupted evaluation of map argument";
    forcing_dot = NULL;
    finish_requests(&job, 1);
}

/* The session and direct workers hold pool_mutex. A snapshot can
   only see successful parents. Their states and sequence numbers are
   immutable and the scheduler keeps them alive until the job exits. */
static R_xlen_t first_completed(RTTask **tasks, R_xlen_t n)
{
    R_xlen_t first = -1;
    for (R_xlen_t i = 0; i < n; ++i) {
        if (!tasks[i]) continue; /* an already collected map batch */
        if (terminal(tasks[i]->state) &&
            (first < 0 || tasks[i]->sequence < tasks[first]->sequence))
            first = i;
    }
    return first;
}

/* A worker needs only the index, never the producers' R results. At
   least one earlier producer must be able to finish independently.
   Once parked, any member of the list can win, including cancellation. */
attribute_hidden R_xlen_t R_live_wait_any(RLiveJob *job, RTTask **tasks, R_xlen_t n)
{
    RTTask *caller = job->task;
    pthread_mutex_lock(&pool_mutex);
    R_xlen_t first = first_completed(tasks, n);
    if (first < 0 && !atomic_load(&caller->cancel)) {
        for (R_xlen_t i = 0; i < n; ++i) {
            if (!can_wait_locked(caller->worker, tasks[i])) continue;
            job->pending = LIVE_RESULT;
            ++any_waiters;
            do {
                park_locked(job, 1);
                first = first_completed(tasks, n);
            } while (first < 0 && job->pending);
            --any_waiters;
            job->pending = LIVE_IDLE;
            break;
        }
    }
    pthread_mutex_unlock(&pool_mutex);
    return first;
}

static R_xlen_t wait_for_any(RTTask **tasks, R_xlen_t n, int batches)
{
    for (;;) {
        pthread_mutex_lock(&pool_mutex);
        R_xlen_t found = first_completed(tasks, n);
        if (found >= 0) {
            pthread_mutex_unlock(&pool_mutex);
            reap_main();
            return found;
        }
        wait_for_progress(batches);
    }
}

SEXP attribute_hidden do_thread_wait_any(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    SEXP futures = CAR(args);
    if (TYPEOF(futures) != VECSXP) error("'futures' must be a list");
    R_xlen_t n = XLENGTH(futures);
    if (!n) return R_NilValue;
    check_future_process();
    PROTECT(futures = R_thread_stable_elements(futures, n));
    RTTask **tasks = (RTTask **) R_alloc(n, sizeof(*tasks));
    for (R_xlen_t i = 0; i < n; ++i) {
        SEXP future = VECTOR_ELT(futures, i);
        tasks[i] = R_thread_worker ? R_thread_captured_future(future, NULL) :
            future_task(future);
    }
    R_xlen_t found = R_thread_worker ? first_completed(tasks, n) :
        wait_for_any(tasks, n, 0);
    UNPROTECT(1);
    return ScalarReal((double) found + 1);
}

/* Forward the original dots without matching their names against
   the loop helper's internal arguments. */
static SEXP run_direct_map(RTMap *map)
{
    SEXP expr = CAR(map->args), env = CADR(map->args), x = CADDR(map->args);
    if (TYPEOF(env) != ENVSXP) error("'envir' must be an environment");
    if (forcing_dot) error("cannot block while evaluating a parallel map argument");
    if (R_thread_native_parent)
        error("cannot block on a shared-heap map inside a native callback");
    initialize_pool(R_thread_width(), 0);
    reap_main();
    R_xlen_t n = map->length;
    int count = LENGTH(map->parts);
    map->cursor = malloc(sizeof(*map->cursor));
    if (!map->cursor) error("cannot allocate map cursor");
    atomic_init(&map->cursor->next, 0);
    map->cursor->refs = 1;
    SEXP result = PROTECT(allocVector(VECSXP, n));
    const char *names[] = {".thread_values", "FUN", ".thread_offset", ".thread_count"};
    SEXP formals = PROTECT(allocList(4));
    SEXP p = formals;
    for (int i = 0; i < 4; i++, p = CDR(p)) {
        SET_TAG(p, install(names[i]));
        SETCAR(p, R_MissingArg);
    }
    SEXP loop = PROTECT(mkCLOSXP(formals, expr, R_BaseNamespace));
    map->dots = PROTECT(R_findVarInFrame(env, R_DotsSymbol));
    SEXP values = PROTECT(allocVector(VECSXP, 4));
    SET_VECTOR_ELT(values, 0, x);
    SET_VECTOR_ELT(values, 1, R_findVarInFrame(env, install("FUN")));
    SET_VECTOR_ELT(values, 2, ScalarInteger(0));
    SET_VECTOR_ELT(values, 3, ScalarReal((double) (1 + (n - 1) / count)));
    for (map->slot = 0; map->slot < count; ++map->slot)
        submit_call(loop, values, NULL, map);
    pthread_mutex_lock(&pool_mutex);
    for (int i = 0; i < count; i++) {
        RTTask *task = map->tasks[i];
        task->remaining = 0;
        enqueue_locked(&ready, task);
    }
    dispatch_locked();
    wait_for_progress(count);

    for (int left = count; left; ) {
        int i = (int)wait_for_any(map->tasks, count, left);
        RTTask *task = map->tasks[i];
        SEXP part = read_result(map->call, task, R_NilValue);
        SEXP indices = CAR(part), answers = CDR(part);
        for (R_xlen_t j = 0; j < XLENGTH(indices); j++)
            SET_VECTOR_ELT(result, (R_xlen_t)REAL(indices)[j], VECTOR_ELT(answers, j));
        pthread_mutex_lock(&pool_mutex);
        drop_handle_locked(task);
        map->tasks[i] = NULL;
        pthread_mutex_unlock(&pool_mutex);
        /* A warning handed control to the caller before the end of
           the input. Reuse this slot if any items remain unclaimed. */
        if (atomic_load_explicit(&map->cursor->next, memory_order_relaxed) < n) {
            map->slot = i;
            submit_call(loop, values, NULL, map);
            pthread_mutex_lock(&pool_mutex);
            task = map->tasks[i];
            task->remaining = 0;
            enqueue_locked(&ready, task);
            dispatch_locked();
            pthread_mutex_unlock(&pool_mutex);
        } else --left;
    }
    SEXP labels = CADDDR(map->args);
    if (labels != R_NilValue) setAttrib(result, R_NamesSymbol, labels);
    UNPROTECT(5);
    return result;
}

static SEXP run_map(void *data)
{
    RTMap *map = data;
    if (!map->size) return run_direct_map(map);
    SEXP args = map->args;
    submit(CAR(args), CADR(args), 1, CADDR(args), map);

    /* Deliver conditions in completion order and keep values in input
       order. Store the part directly so packed results stay lazy. */
    RTTask *pending[RT_MAX_BATCHES];
    int n = map->submitted;
    memcpy(pending, map->tasks, n * sizeof(*pending));
    for (int left = n; left; left--) {
        R_xlen_t i = wait_for_any(pending, n, 0);
        SEXP value = read_result(map->call, pending[i], R_NilValue);
        SET_VECTOR_ELT(map->parts, i, value);
        pending[i] = NULL;
    }
    return R_thread_combine(map->parts, CADDDR(args));
}

/* On a nonlocal exit this cancels only this map's unfinished jobs.
   No R code runs here, including while unwinding a lazy argument. */
static void release_map(void *data)
{
    RTMap *map = data;
    drop_map(map->cursor);
    if (!map->submitted) return;
    pthread_mutex_lock(&pool_mutex);
    for (int i = 0; i < map->submitted; i++)
        if (map->tasks[i]) drop_handle_locked(map->tasks[i]);
    pthread_mutex_unlock(&pool_mutex);
    notify_main();
}

static int future_descriptor(SEXP future)
{
    RTTask *task = get_future(future);
    /* Registration and terminal transitions use the same lock.
       A late subscriber gets an already-readable descriptor. */
    pthread_mutex_lock(&pool_mutex);
    if (task->event_fd < 0)
        task->event_fd = eventfd(terminal(task->state), EFD_NONBLOCK | EFD_CLOEXEC);
    int fd = task->event_fd;
    pthread_mutex_unlock(&pool_mutex);
    if (fd < 0) error("cannot create a future notification descriptor");
    return fd;
}

/* Each event loop owns one eventfd. Its external pointer protects an
   indexed list of futures and registration data, used only by R. */
static void event_set_finalizer(SEXP handle)
{
    RTEventSet *set = R_ExternalPtrAddr(handle);
    if (!set) return;
    R_ClearExternalPtr(handle);
    if (pool_pid != getpid()) {
        close(set->fd);
        return;
    }
    pthread_mutex_lock(&pool_mutex);
    while (set->waiting) recycle_watch_locked(set->waiting, 0);
    while (set->ready) recycle_watch_locked(set->ready, 1);
    pthread_mutex_unlock(&pool_mutex);
    close(set->fd);
    while (set->spare) {
        RTWatch *w = set->spare;
        set->spare = w->next;
        free(w);
    }
    free(set);
}

static int watch_task_locked(RTEventSet *set, RTTask *task)
{
    for (RTWatch *w = task->watches; w; w = w->sibling)
        if (w->set == set) {
            ++w->registrations;
            return w->key;
        }
    RTWatch *w = set->spare;
    if (w) set->spare = w->next;
    else {
        if (set->pending == INT_MAX || !(w = malloc(sizeof(*w)))) return 0;
        w->key = set->pending + 1;
        w->set = set;
    }
    ++set->pending;
    w->registrations = 1;
    w->owner = &task->watches;
    w->sibling = task->watches;
    if (w->sibling) w->sibling->owner = &w->sibling;
    task->watches = w;
    link_watch(&set->waiting, w);
    if (terminal(task->state)) ready_watch_locked(w);
    return w->key;
}

static RTEventSet *event_set(SEXP handle)
{
    if (TYPEOF(handle) != EXTPTRSXP || R_ExternalPtrTag(handle) != events_tag)
        return NULL;
    return R_ExternalPtrAddr(handle);
}

/* A direct reader holds the handle and only needs the distinct count. */
attribute_hidden int R_live_event_count(SEXP handle)
{
    RTEventSet *set = event_set(handle);
    if (!set) return -1;
    pthread_mutex_lock(&pool_mutex);
    int pending = set->pending;
    pthread_mutex_unlock(&pool_mutex);
    return pending;
}

/* Only the session adds or recycles watches. Reserve a slot before
   changing the scheduler, allowing for a finalizer to use the same
   set while the larger vector is being allocated. */
static SEXP event_slots(SEXP handle, RTEventSet *set)
{
    SEXP slots = R_ExternalPtrProtected(handle);
    while (set->pending == xlength(slots)) {
        R_xlen_t n = set->pending;
        SEXP more = PROTECT(allocVector(VECSXP, n ? 2 * n : 8));
        slots = R_ExternalPtrProtected(handle);
        if (xlength(slots) == n) {
            for (R_xlen_t i = 0; i < n; i++)
                SET_VECTOR_ELT(more, i, VECTOR_ELT(slots, i));
            R_SetExternalPtrProtected(handle, more);
            slots = more;
        }
        UNPROTECT(1);
    }
    return slots;
}

SEXP attribute_hidden do_thread_events(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    check_future_process();
    if (PRIMVAL(op) == 0) {
        initialize_pool(R_thread_width(), 0);
        R_thread_trust_finalizer(event_set_finalizer);
        SEXP handle = PROTECT(R_MakeExternalPtr(NULL, events_tag, R_NilValue));
        R_RegisterCFinalizerEx(handle, event_set_finalizer, TRUE);
        RTEventSet *set = calloc(1, sizeof(*set));
        if (!set) error("cannot allocate thread event set");
        set->fd = eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK);
        if (set->fd == -1) {
            free(set);
            error("cannot create thread event set");
        }
        R_SetExternalPtrAddr(handle, set);
        SEXP descriptor = PROTECT(ScalarInteger(set->fd));
        setAttrib(handle, install("fd"), descriptor);
        UNPROTECT(2);
        return handle;
    }
    SEXP handle = CAR(args);
    RTEventSet *set = event_set(handle);
    if (!set) error("expected a live thread event set");
    if (PRIMVAL(op) == 3) return ScalarInteger(set->pending);
    if (PRIMVAL(op) == 1) {
        RTTask *task = get_future(CADR(args));
        SEXP data = PROTECT(CONS(CADDR(args), R_NilValue));
        SEXP entry = PROTECT(CONS(CADR(args), data));
        SEXP slots = event_slots(handle, set);
        pthread_mutex_lock(&pool_mutex);
        int key = watch_task_locked(set, task);
        pthread_mutex_unlock(&pool_mutex);
        if (!key) error("cannot allocate thread event subscription");
        SEXP previous = VECTOR_ELT(slots, key - 1);
        if (previous != R_NilValue) SETCDR(data, CDR(previous));
        SET_VECTOR_ELT(slots, key - 1, entry);
        UNPROTECT(2);
        return R_NilValue;
    }
    pthread_mutex_lock(&pool_mutex);
    int count = set->count;
    pthread_mutex_unlock(&pool_mutex);
    if (!count) return allocVector(VECSXP, 0);
    SEXP groups = PROTECT(allocVector(VECSXP, count));
    int *keys = (int *) R_alloc(count, sizeof(int));
    R_xlen_t total = 0;
    pthread_mutex_lock(&pool_mutex);
    /* New jobs can finish while the result vector is being allocated.
       Keep the descriptor readable if any events remain. */
    int n = 0;
    while (set->ready && n < count) {
        RTWatch *w = set->ready;
        keys[n++] = w->key;
        total += w->registrations;
        recycle_watch_locked(w, 1);
    }
    pthread_mutex_unlock(&pool_mutex);
    /* Detach the registrations before allocating again. A finalizer
       can then reuse any of the slots without affecting this poll. */
    SEXP slots = R_ExternalPtrProtected(handle);
    for (int i = 0; i < n; i++) {
        int slot = keys[i] - 1;
        SET_VECTOR_ELT(groups, i, CDR(VECTOR_ELT(slots, slot)));
        SET_VECTOR_ELT(slots, slot, R_NilValue);
    }
    /* Each chain starts at its most recent registration. */
    SEXP ready = PROTECT(allocVector(VECSXP, total));
    for (int i = n; i > 0; --i)
        for (SEXP p = VECTOR_ELT(groups, i - 1); p != R_NilValue; p = CDR(p))
            SET_VECTOR_ELT(ready, --total, CAR(p));
    UNPROTECT(2);
    return ready;
}

SEXP attribute_hidden do_thread_info(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    if (pool_started && pool_pid != getpid())
        error("a native thread pool cannot be reused after fork");
    if (PRIMVAL(op) == 0) {
        if (CAR(args) != R_NilValue)
            return ScalarInteger(future_descriptor(CAR(args)));
        initialize_pool(R_thread_width(), 0);
        return ScalarInteger(notification_pipe[0]);
    }
    if (PRIMVAL(op) == 1) {
        drain_notifications(NULL);
        return R_NilValue;
    }
    if (CAR(args) != R_NilValue) {
        RTTask *task = get_future(CAR(args));
        const char *labels[] = {"input_shared_bytes", "input_snapshot_bytes",
                               "result_shared_bytes", "result_snapshot_bytes",
                               "worker", "worker_copy_bytes", "direct", "lookups",
                               "collections", "adopted_pages", "adopted_bytes",
                               "peak_roots", "bytecode", "native_calls", "requests",
                               "first_request_seconds", "request_seconds",
                               "collection_seconds", "peak_heap_bytes", "waiting",
                               "session_requests"};
        int n = (int) (sizeof(labels) / sizeof(*labels));
        SEXP result = PROTECT(allocVector(REALSXP, n));
        SEXP names = PROTECT(allocVector(STRSXP, n));
        for (int i = 0; i < n; ++i) SET_STRING_ELT(names, i, mkChar(labels[i]));
        pthread_mutex_lock(&pool_mutex);
        REAL(result)[0] = (double) task->input_shared_bytes;
        REAL(result)[1] = (double) task->input_snapshot_bytes;
        REAL(result)[2] = terminal(task->state) ? (double)task->result_shared_bytes : NA_REAL;
        REAL(result)[3] = terminal(task->state) ? (double)task->result_snapshot_bytes : NA_REAL;
        REAL(result)[4] = task->worker ? task->worker->index + 1 : NA_REAL;
        REAL(result)[5] = terminal(task->state) ? (double)task->worker_copy_bytes : NA_REAL;
        RLiveJob *job = task->live;
        REAL(result)[6] = job != NULL;
        REAL(result)[7] = job ? (double)job->lookups : NA_REAL;
        REAL(result)[8] = job && terminal(task->state) ? (double)job->collections : NA_REAL;
        int published = job && task->state == RT_SUCCESS;
        REAL(result)[9] = published ? (double)job->adopted_pages : NA_REAL;
        REAL(result)[10] = published ? (double)job->adopted_bytes : NA_REAL;
        REAL(result)[11] = job ? (double)job->peak_roots : NA_REAL;
        REAL(result)[12] = job && terminal(task->state) ? (double)job->bytecode : NA_REAL;
        REAL(result)[13] = job ? (double)job->native_calls : NA_REAL;
        int done = job && terminal(task->state);
        REAL(result)[14] = done ? (double)job->requests : NA_REAL;
        REAL(result)[15] = done && job->requests ? job->first_request_seconds : NA_REAL;
        REAL(result)[16] = done ? job->request_seconds : NA_REAL;
        REAL(result)[17] = done ? job->collection_seconds : NA_REAL;
        REAL(result)[18] = done ? (double)job->peak_heap_bytes : NA_REAL;
        REAL(result)[19] = job && task->state == RT_RUNNING &&
            job->pending == LIVE_RESULT;
        REAL(result)[20] = done ? (double)job->session_requests : NA_REAL;
        pthread_mutex_unlock(&pool_mutex);
        setAttrib(result, R_NamesSymbol, names);
        UNPROTECT(2);
        return result;
    }
    const char *labels[] = {"backend", "workers", "pending", "max_workers",
                           "experimental", "pinned_bytes", "detached_bytes", "live_tasks",
                           "snapshot_bytes", "snapshot_workers",
                           "young_collections", "joint_collections", "park_seconds",
                           "gc_pause_seconds", "native_pause_seconds",
                           "requests", "session_requests"};
    int n = (int) (sizeof(labels) / sizeof(*labels));
    SEXP result = PROTECT(allocVector(VECSXP, n));
    SEXP names = PROTECT(allocVector(STRSXP, n));
    for (int i = 0; i < n; ++i) SET_STRING_ELT(names, i, mkChar(labels[i]));
    setAttrib(result, R_NamesSymbol, names);
    SET_VECTOR_ELT(result, 0, mkString("linux-glibc"));
    SET_VECTOR_ELT(result, 1, ScalarInteger(worker_count));
    pthread_mutex_lock(&pool_mutex);
    int pending = outstanding;
    pthread_mutex_unlock(&pool_mutex);
    SET_VECTOR_ELT(result, 2, ScalarInteger(pending));
    SET_VECTOR_ELT(result, 3, ScalarInteger(RT_MAX_WORKERS));
    SET_VECTOR_ELT(result, 4, ScalarLogical(TRUE));
    SET_VECTOR_ELT(result, 5, ScalarReal((double) R_thread_pinned_bytes()));
    SET_VECTOR_ELT(result, 6, ScalarReal((double) R_thread_detached_bytes()));
    SET_VECTOR_ELT(result, 7, ScalarInteger(live_tasks));
    SET_VECTOR_ELT(result, 8, ScalarReal((double) R_thread_snapshot_bytes()));
    SET_VECTOR_ELT(result, 9, ScalarInteger(snapshot_count));
    SET_VECTOR_ELT(result, 10, ScalarReal((double)young_collections));
    SET_VECTOR_ELT(result, 11, ScalarReal((double)joint_collections));
    SET_VECTOR_ELT(result, 12, ScalarReal(park_seconds));
    SET_VECTOR_ELT(result, 13, ScalarReal(gc_pause_seconds));
    SET_VECTOR_ELT(result, 14, ScalarReal(native_pause_seconds));
    SET_VECTOR_ELT(result, 15, ScalarReal((double)completed_requests));
    SET_VECTOR_ELT(result, 16, ScalarReal((double)completed_session_requests));
    UNPROTECT(2);
    return result;
}

#else
/* The serial interpreter remains buildable on unsupported platforms. */
attribute_hidden void R_thread_select_wait(int entering) {}
attribute_hidden RTTask *R_thread_future(SEXP future) { return NULL; }
attribute_hidden SEXP R_thread_hold_results(RTDependency *inputs) { return NULL; }
#define UNAVAILABLE(name) \
SEXP attribute_hidden name(SEXP call, SEXP op, SEXP args, SEXP rho) \
{ error("native thread backend requires Linux/glibc and a shared libR build"); }
UNAVAILABLE(do_thread_background)
UNAVAILABLE(do_thread_then)
UNAVAILABLE(do_thread_wait)
UNAVAILABLE(do_thread_status)
UNAVAILABLE(do_thread_cancel)
UNAVAILABLE(do_thread_wait_any)
UNAVAILABLE(do_thread_info)
UNAVAILABLE(do_thread_events)
#endif
