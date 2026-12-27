/* Experimental native thread scheduler.
 *
 * Copyright (C) 2026
 * Distributed under the same GPL-2-or-3 terms as R.
 *
 * Workers use thread-local allocation areas in the shared heap. Each
 * task owns its evaluation state and retains its predecessor.
 */
#ifndef _GNU_SOURCE
# define _GNU_SOURCE 1
#endif
#ifdef HAVE_CONFIG_H
# include <config.h>
#endif
#define R_USE_SIGNALS 1
#include <Defn.h>
#include <Internal.h>
#include <Rthread.h>
#include <limits.h>
#define R_INTERFACE_PTRS 1
#include <Rinterface.h>

attribute_hidden void (*R_thread_completion_handler)(void *);
attribute_hidden void (*R_thread_prepare_exit)(void);

/* Invalid settings are diagnosed at submission, including before a
   pool exists. They leave the dispatch limit of an active pool alone. */
static int configured_width(void)
{
#ifdef R_LIVE_RUNTIME
    SEXP setting = R_live_thread_option(R_ThreadsSymbol);
#else
    SEXP setting = GetOption1(R_ThreadsSymbol);
#endif
    if (isNull(setting)) return 2;
    double n;
    if (OBJECT(setting) || (TYPEOF(setting) != INTSXP && TYPEOF(setting) != REALSXP) ||
        XLENGTH(setting) != 1 || !R_FINITE(n = asReal(setting)) ||
        n < 1 || n > RT_MAX_WORKERS || n != (int)n)
        return 0;
    return (int)n;
}

attribute_hidden int R_thread_width(void)
{
    int count = configured_width();
    if (!count)
        error("options(threads=) must be an integer from 1 to %d in this experimental backend",
              RT_MAX_WORKERS);
    return count;
}

#ifdef R_NATIVE_THREADS
#include <pthread.h>
#include <stdatomic.h>
#include <unistd.h>
#include <fcntl.h>
#include <time.h>
#include <errno.h>
#include <signal.h>
#include <sys/eventfd.h>
#include <R_ext/eventloop.h>

typedef enum {
    RT_QUEUED, RT_RUNNING, RT_PUBLISHING, RT_SUCCESS, RT_FAILED, RT_CANCELLED
} RTState;
typedef struct RTWorker RTWorker;
typedef struct RTMap RTMap;
typedef struct RTWatch RTWatch;
typedef struct RTWait RTWait;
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
/* The caller owns one registration per supplied handle. A completion
   or cancellation detaches all of them before waking that caller. */
struct RTWait {
    RTTask *caller;
    RTWait *next, **previous;
};
typedef struct { RTTask *head, *tail; } RTQueue;
typedef struct RTLocalArgument {
    SEXP promise, value;
    RLiveStreams *streams;
    struct RTLocalArgument *previous;
} RTLocalArgument;
/* A task can answer a child while waiting for its own argument. Keep
   the outstanding promise and reply separate from the current lookup. */
typedef struct RTArgument {
    struct RTArgument *next, **previous;
    RTTask *task; /* NULL if the requester has unwound */
    RTMap *map;
    RLiveArguments *scope; /* NULL once the reply is ready */
    SEXP promise, value;
    bool started, catch_errors, error;
} RTArgument;
struct RTTask {
    RLiveJob job;
    RTMap *map;
    RTArgument *waiting_argument;
    RTLocalArgument *forcing; /* evaluations on this worker's own stack */
    RTTask *next, **previous, *reap_next;
    RTTask *queue_next, *queue_previous;
    RTTask *parent, *consumers, *last_consumer;
    RTTask *previous_sibling, *next_sibling;
    RTWait *waiters, *waiting;
    RTTask *handed_to; /* one requested future per parked wait */
    int priority; /* callers that handed their slots to this job */
    R_xlen_t nwait;
    RTWatch *watches;
    atomic_int cancel;
    RTState state, outcome;
    RLiveLimit limit;
    int handle; /* held by an R future or the active map */
    int blocked, reap_queued, event_fd, dependency_failed;
    unsigned long sequence;
    RTWorker *worker;
    RLiveStacks *stacks;
    char *error;
};
/* The queue holds one entry with the immutable call shared by every
   runner. Only admitted runners have an interpreter and a result. */
struct RTMap {
    RLiveMap cursor;
    RTMap *next, **previous;
    RTTask entry;
    RTTask *runners;
    RTQueue results;
    RLiveArguments arguments;
    R_xlen_t length;
    int refs, running, stopped;
    bool queued, failed;
    RLiveAnswer pending;
};
struct RTWorker {
    pthread_t thread;
    pthread_cond_t wake;
    /* A reader writes only its own line. A writer visits all active slots. */
    _Alignas(64) atomic_int reading;
    _Atomic(SEXP) promise;
    int index, spin;
    atomic_int idle;
    atomic_bool yield;
    bool running;
    RTTask *preferred;
    RTTask *claimant; /* parked between map inputs on this worker */
    RTQueue resumable;
    RTWorker *next;
    RLiveStacks *stacks, *spare;
    RTTask runner; /* available when runner.map is NULL */
};

/* Pool state transitions are under pool_mutex. Cancellation is atomic. */
static pthread_mutex_t pool_mutex = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t main_wake = PTHREAD_COND_INITIALIZER;
static RTWorker workers[RT_MAX_WORKERS];
static int worker_count, pool_limit, pool_started, reaping, shutting_down;
/* A slot belongs to a running worker. A stack belongs to a task.
   Retained workers outside the current width can still take a slot to
   resume a pinned stack. Give those slots out in arrival order. */
static int active_slots;
static RTWorker *resume_head, *resume_tail;
static atomic_bool rotate;
static unsigned long completed_sequence;
static RTTask *all_tasks, *reap_tasks;
/* Remain registered through warnings, unwinding and the last writer. */
static RTMap *all_maps;
static RLiveArguments *active_arguments;
static RTQueue ready, handoffs;
static RTArgument *argument_requests, **argument_tail = &argument_requests;
static int live_tasks;
static int notification_pipe[2] = {-1, -1};
static bool notification_pending;
static SEXP future_tag, events_tag;
static volatile sig_atomic_t pool_inherited;
static void future_finalizer(SEXP);

/* A running worker is either reading session objects, parked
   for GC, or waiting for a session operation. Only the first counts as
   a reader. Never hold pool_mutex over a call into the R evaluator. */
attribute_hidden int R_live_jobs;
static int live_readers, servicing, pause_depth;
static atomic_int session_waiting, tables_closed, table_waiters;
static _Atomic(SEXP) changing_promise;
static pthread_cond_t readers_done = PTHREAD_COND_INITIALIZER;
static size_t young_collections, joint_collections, table_updates;
static size_t completed_requests, completed_session_requests, exclusive_jobs;
static size_t worker_pages, worker_collections, worker_vector_reuses;
static size_t host_calls, promoted_jobs;
static RLivePause pause_reason;
static double parked_at, park_seconds, gc_wait_seconds, gc_pause_seconds, native_pause_seconds;
static atomic_int live_paused, publication_pending;
enum { PROGRESS_READY, WAIT_FUTURE, WAIT_MAP };
/* A worker posting a session request writes both flags before parking.
   Keep them together so the handoff can use one cache line. */
static struct {
    atomic_int requests, progress;
} session_flags;
static atomic_bool gc_requested;
static size_t retired_nodes, retired_vectors, gc_node_budget, gc_vector_budget;
enum { LIVE_IDLE, LIVE_REQUEST };
static RLiveJob *requests;
static pthread_cond_t live_wake = PTHREAD_COND_INITIALIZER;
static void wake_main_locked(void);
static bool service_argument_locked(RTMap *);
static bool try_start_lookups(RTWorker *, bool);
static void start_lookups(RLiveJob *);
static void end_lookups_locked(RTWorker *);
static void notify_main_locked(void);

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

enum { WORKING, POLLING, SLEEPING };

/* The pool mutex orders changes to these flags. Outside the lock,
   workers and the session poll for wakeups and replies, then recheck
   under the lock before acting. The session tests the request and
   publication flags with acquire and takes the lock to drain the
   queues. A release store suffices for both uses.
   Reader admission uses a separate handshake in R_live_close_reads
   and try_start_lookups that requires sequential consistency. */
static void set_pool_flag_locked(atomic_int *flag, int state)
{
    atomic_store_explicit(flag, state, memory_order_release);
}

/* A successful poll extends the next one, an idle interval shortens it.
   The flag is only a hint outside the lock. Recheck it under the mutex
   before sleeping so a submission cannot slip between the two waits. */
static void poll_locked(atomic_int *flag, int *window)
{
    int us = *window ? *window : 32;
    double until = R_live_time() + us * 1e-6;
    pthread_mutex_unlock(&pool_mutex);
    do {
        for (int i = 0; i < 32; ++i) {
            if (!atomic_load_explicit(flag, memory_order_relaxed)) goto done;
#if defined(__i386__) || defined(__x86_64__)
            __builtin_ia32_pause();
#endif
        }
    } while (R_live_time() < until);
done:
    pthread_mutex_lock(&pool_mutex);
    if (*flag) *window = us > 16 ? us / 2 : us;
    else *window = us < 128 ? us * 2 : us;
}

static void wake_worker_locked(RTWorker *worker)
{
    int state = worker->idle;
    set_pool_flag_locked(&worker->idle, WORKING);
    if (state == SLEEPING) pthread_cond_signal(&worker->wake);
}

static bool requested_locked(void)
{
    return ready.head && ready.head->priority;
}

static bool rotate_locked(void)
{
    return active_slots > pool_limit ||
        (active_slots == pool_limit && (resume_head || requested_locked()));
}

/* A map or a completed predecessor can make several tasks ready at
   once. Wake the available workers together. No runner needs to wait
   for another to start before it can take work from the queue. */
static void dispatch_locked(void)
{
    if (live_paused) return;
    int available = pool_limit - active_slots;
    atomic_store_explicit(&rotate, rotate_locked(), memory_order_relaxed);
    if (available <= 0) return;
    if (resume_head && !requested_locked()) {
        wake_worker_locked(resume_head);
        return;
    }
    RTTask *next = ready.head;
    R_xlen_t unclaimed = 0;
    for (int i = 0; i < pool_limit; ++i) {
        if (!workers[i].idle) continue;
        while (unclaimed <= 0) {
            if (!next) return;
            RTMap *map = next->map;
            unclaimed = map ? map->length - atomic_load_explicit(
                &map->cursor.next, memory_order_relaxed) : 1;
            next = next->queue_next;
        }
        wake_worker_locked(&workers[i]);
        if (!--available) return;
        --unclaimed;
    }
}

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

/* The next slot can belong to a different worker after a width change.
   Give it the requested job without reserving either the job or the slot. */
static void prefer_locked(RTTask *task)
{
    if (task == ready.head) return;
    dequeue_locked(&ready, task);
    task->queue_next = ready.head;
    ready.head->queue_previous = task;
    ready.head = task;
}

static void request_slot_locked(RTWorker *worker)
{
    if (resume_tail) resume_tail->next = worker;
    else resume_head = worker;
    resume_tail = worker;
}

/* A fresh job can take a released slot ahead of a pinned resumption.
   Its worker may be anywhere in the slot queue after a width change.
   Keep local resumptions ready to run at the next checkpoint. */
static void take_slot_locked(RTWorker *worker)
{
    RTWorker *prev = NULL;
    for (RTWorker *w = resume_head; w != worker; w = w->next) prev = w;
    if (prev) prev->next = worker->next;
    else resume_head = worker->next;
    if (resume_tail == worker) resume_tail = prev;
    worker->next = NULL;
}

/* A worker joins the queue only when idle. While running, it notices
   ready siblings at its own safe checkpoints without taking the lock. */
static void resume_task_locked(RTTask *task)
{
    RTWorker *worker = task->worker;
    if (!worker->running && !worker->resumable.head) request_slot_locked(worker);
    enqueue_locked(&worker->resumable, task);
    atomic_store_explicit(&worker->yield, true, memory_order_relaxed);
}

static void wake_argument_locked(RTTask *task)
{
    task->waiting_argument = NULL;
    resume_task_locked(task);
    dispatch_locked();
}

static void free_argument_locked(RTArgument *request)
{
    *request->previous = request->next;
    if (request->next) request->next->previous = request->previous;
    else argument_tail = request->previous;
    free(request);
}

/* A cancelled requester can leave during a nested callback. The
   evaluator still owns an active request until it supplies a reply. */
static void abandon_argument(void *data)
{
    RTArgument *request = data;
    pthread_mutex_lock(&pool_mutex);
    if (request->scope && request->started) request->task = NULL;
    else free_argument_locked(request);
    pthread_mutex_unlock(&pool_mutex);
}

static void reply_argument_locked(RTArgument *request)
{
    request->scope = NULL;
    if (!request->task) free_argument_locked(request);
    else if (request->task->waiting_argument == request) wake_argument_locked(request->task);
}

static void open_arguments_locked(RLiveArguments *args, SEXP dots)
{
    RTTask *owner = R_live ? R_live->job->task : NULL;
    *args = (RLiveArguments){ .dots = dots, .streams = R_live_streams,
                             .owner = owner, .pending = R_PendingPromises,
                             .forcing = owner ? owner->forcing : NULL,
                             .next = active_arguments, .previous = &active_arguments };
    if (active_arguments) active_arguments->previous = &args->next;
    active_arguments = args;
}

static void close_arguments_locked(RLiveArguments *args)
{
    *args->previous = args->next;
    if (args->next) args->next->previous = args->previous;
    /* An independently retained child can outlive the caller. A request
       not yet evaluated continues as an ordinary shared promise. */
    RTArgument *next;
    for (RTArgument *a = argument_requests; a; a = next) {
        next = a->next;
        if (a->scope == args) reply_argument_locked(a);
    }
}

attribute_hidden void R_live_open_arguments(RLiveArguments *args, SEXP dots)
{
    /* No worker can request an argument from a serial map after fork. */
    if (pool_inherited) {
        *args = (RLiveArguments){ .streams = R_live_streams };
        return;
    }
    pthread_mutex_lock(&pool_mutex);
    open_arguments_locked(args, dots);
    pthread_mutex_unlock(&pool_mutex);
}

attribute_hidden void R_live_close_arguments(RLiveArguments *args)
{
    pthread_mutex_lock(&pool_mutex);
    close_arguments_locked(args);
    pthread_mutex_unlock(&pool_mutex);
}

static void wake_waiter_locked(RTTask *task)
{
    RTTask *child = task->handed_to;
    if (child) {
        task->handed_to = NULL;
        /* Cancellation or another result can end the wait before this
           job starts. Keep all remaining requests at the front. */
        if (!--child->priority && child->state == RT_QUEUED &&
            child->queue_next && child->queue_next->priority) {
            dequeue_locked(&ready, child);
            enqueue_locked(&ready, child);
        }
    }
    for (R_xlen_t i = 0; i < task->nwait; ++i) {
        RTWait *w = &task->waiting[i];
        *w->previous = w->next;
        if (w->next) w->next->previous = w->previous;
    }
    task->waiting = NULL;
    resume_task_locked(task);
}

static void register_task_locked(RTTask *task)
{
    task->previous = &all_tasks;
    task->next = all_tasks;
    if (all_tasks) all_tasks->previous = &task->next;
    all_tasks = task;
    ++live_tasks;
}

static void close_map_locked(RTMap *map)
{
    if (!map->queued) return;
    dequeue_locked(&ready, &map->entry);
    map->queued = false;
}

static void queue_map_locked(RTMap *map)
{
    if (map->queued || map->stopped || map->failed ||
        atomic_load_explicit(&map->cursor.next, memory_order_relaxed) >= map->length)
        return;
    enqueue_locked(&ready, &map->entry);
    map->queued = true;
    dispatch_locked();
}

/* Only the session releases references, under the same lock as
   admission. Cancelled runners retain the cursor until they unwind. */
static void drop_map_locked(RTMap *map)
{
    if (!--map->refs) {
        *map->previous = map->next;
        if (map->next) map->next->previous = map->previous;
        --R_live_jobs;
        free(map);
    }
}

static RTTask *next_for_worker(RTWorker *worker)
{
    if (live_paused || active_slots >= pool_limit) return NULL;
    if (resume_head && !requested_locked()) {
        if (worker != resume_head) return NULL;
        take_slot_locked(worker);
        RTTask *task = worker->resumable.head;
        dequeue_locked(&worker->resumable, task);
        if (worker->claimant == task) worker->claimant = NULL;
        atomic_store_explicit(&worker->yield, worker->resumable.head != NULL,
                              memory_order_relaxed);
        return task;
    }
    if (worker->index >= pool_limit || shutting_down) return NULL;
    if (worker->resumable.head) take_slot_locked(worker);
    while (ready.head && ready.head->map) {
        RTMap *map = ready.head->map;
        R_xlen_t at = atomic_fetch_add_explicit(&map->cursor.next, 1,
                                               memory_order_relaxed);
        if (at + 1 >= map->length) close_map_locked(map);
        if (at >= map->length) continue;
        /* Keep one runner per worker. A parked or unpublished runner
           still owns the slot when another input starts here. */
        RTTask *task = worker->runner.map ? malloc(sizeof(*task)) : &worker->runner;
        if (!task) {
            map->failed = true;
            close_map_locked(map);
            set_pool_flag_locked(&session_flags.progress, PROGRESS_READY);
            pthread_cond_signal(&main_wake);
            continue;
        }
        *task = (RTTask) { .job = map->entry.job, .map = map, .handle = 1,
                           .event_fd = -1 };
        task->job.task = task;
        task->job.map_first = at;
        task->next_sibling = map->runners;
        if (map->runners) map->runners->previous_sibling = task;
        map->runners = task;
        ++map->refs;
        ++map->running;
        register_task_locked(task);
        return task;
    }
    return ready.head;
}

static void schedule_reap_locked(RTTask *task)
{
    if (!terminal(task->state) || task->reap_queued ||
        task->handle || task->consumers) return;
    set_pool_flag_locked(&publication_pending, 1);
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

/* Only the session publishes results. Send cancelled jobs through
   the same handoff, even before startup. */
static void handoff_locked(RTTask *task, RTState state)
{
    if (task->state == RT_QUEUED && !task->blocked) dequeue_locked(&ready, task);
    task->state = RT_PUBLISHING;
    task->outcome = state;
    enqueue_locked(&handoffs, task);
    set_pool_flag_locked(&publication_pending, 1);
    /* Account once per completed runner, independent of map length. */
    size_t nodes, vectors;
    R_live_retired_usage(&task->job, &nodes, &vectors);
    retired_nodes += nodes;
    retired_vectors += vectors;
    if (!gc_requested && ((nodes && retired_nodes >= gc_node_budget) ||
                          (vectors && retired_vectors >= gc_vector_budget))) {
        gc_requested = true;
        wake_main_locked();
        notify_main_locked();
    }
}

/* Called by the session before admitting its first job and after each
   shared collection, while every worker allocation area is stopped. */
attribute_hidden void R_live_set_gc_budget(size_t nodes, size_t vectors)
{
    if (!pool_started || pool_inherited) return;
    pthread_mutex_lock(&pool_mutex);
    retired_nodes = retired_vectors = 0;
    gc_node_budget = nodes;
    gc_vector_budget = vectors;
    gc_requested = false;
    pthread_mutex_unlock(&pool_mutex);
}

/* The session detaches the entire list before servicing it. The flag
   describes requests still on the queue, including those submitted
   while the session handles the detached list. */
static void publish_requests_locked(void)
{
    set_pool_flag_locked(&session_flags.requests, requests != NULL);
}

static void signal_cancel_locked(RTTask *task)
{
    atomic_store(&task->cancel, 1);
    if (task->waiting) {
        wake_waiter_locked(task);
        dispatch_locked();
        return;
    }
    if (task->waiting_argument) {
        wake_argument_locked(task);
        return;
    }
    RLiveJob *job = &task->job;
    if (!job->pending) {
        /* A replacement handler can cancel the worker that is waiting
           for that same replacement to finish. */
        if (table_waiters) pthread_cond_broadcast(&live_wake);
        return;
    }
    if (job->pending == LIVE_REQUEST) {
        /* The session may be unable to service requests until a replacement
           finishes. Withdraw queued requests, leaving any reply already in
           progress to wake its worker when it is safe to release the job. */
        RLiveJob **link = &requests;
        while (*link && *link != job) link = &(*link)->next;
        if (!*link) return;
        *link = job->next;
        publish_requests_locked();
    }
    set_pool_flag_locked(&job->pending, LIVE_IDLE);
    pthread_cond_broadcast(&live_wake);
}

static void wake_main_locked(void)
{
    set_pool_flag_locked(&session_flags.progress, PROGRESS_READY);
    dispatch_locked();
    pthread_cond_signal(&main_wake);
}

static void cancel_task_locked(RTTask *task)
{
    if (task->state == RT_QUEUED) {
        handoff_locked(task, RT_CANCELLED);
        wake_main_locked();
    } else if (task->state == RT_RUNNING)
        signal_cancel_locked(task);
}

/* Only the active caller owns the runner list. Cancellation drops
   all handles together and no longer maintains these links. */
static void unlink_runner_locked(RTTask *task)
{
    RTTask *prev = task->previous_sibling, *next = task->next_sibling;
    if (prev) prev->next_sibling = next;
    else task->map->runners = next;
    if (next) next->previous_sibling = prev;
}

/* A continuation has one predecessor. Keep it linked until publication
   even if its R handle dies, so the input box stays available. Failures
   are handed off iteratively by the session, including long chains. */
static void finish_task_locked(RTTask *task)
{
    task->state = task->outcome;
    task->sequence = ++completed_sequence;
    if (task->map && task->handle) {
        /* Ordinary answers are already in the shared list. Only a
           condition needs a separate trip through the caller. */
        if (task->state == RT_SUCCESS && !task->job.has_warnings) {
            unlink_runner_locked(task);
            task->handle = 0;
        } else enqueue_locked(&task->map->results, task);
    }
    for (RTTask *child = task->consumers; child; child = child->next_sibling) {
        if (child->state >= RT_PUBLISHING) continue;
        if (task->state == RT_SUCCESS) {
            child->blocked = 0;
            enqueue_locked(&ready, child);
        } else {
            fail_dependency(child, task);
            handoff_locked(child, RT_FAILED);
        }
    }
    RTTask *parent = task->parent;
    if (parent) {
        RTTask *prev = task->previous_sibling, *next = task->next_sibling;
        if (prev) prev->next_sibling = next;
        else parent->consumers = next;
        if (next) next->previous_sibling = prev;
        else parent->last_consumer = prev;
        if (!parent->consumers && !parent->handle) cancel_task_locked(parent);
        schedule_reap_locked(parent);
        task->parent = task->previous_sibling = task->next_sibling = NULL;
    }
    schedule_reap_locked(task);
    if (task->event_fd >= 0) signal_event(task->event_fd);
    for (RTWatch *w = task->watches; w; w = w->sibling)
        ready_watch_locked(w);
    while (task->waiters) wake_waiter_locked(task->waiters->caller);
    wake_main_locked();
}

static void schedule_task_locked(RTTask *task)
{
    RTTask *parent = task->parent;
    if (parent) {
        task->previous_sibling = parent->last_consumer;
        if (parent->last_consumer) parent->last_consumer->next_sibling = task;
        else parent->consumers = task;
        parent->last_consumer = task;
        if (parent->state != RT_SUCCESS) {
            task->blocked = 1;
            if (terminal(parent->state)) {
                fail_dependency(task, parent);
                handoff_locked(task, RT_FAILED);
                wake_main_locked();
            }
            return;
        }
    }
    if (!task->blocked) {
        enqueue_locked(&ready, task);
        dispatch_locked();
    }
}

/* The pipe advertises pool activity, not the number of requests. Keep
   one byte outstanding until the session drains it. Enqueue and drain
   share the pool lock so a new request cannot lose its notification. */
static void notify_main_locked(void)
{
    if (!notification_pending && notification_pipe[1] >= 0) {
        unsigned char byte = 1;
        ssize_t written;
        do { written = write(notification_pipe[1], &byte, 1); }
        while (written < 0 && errno == EINTR);
        notification_pending = written == 1;
    }
}

static void enqueue_request_locked(RLiveJob *job)
{
    job->next = requests;
    requests = job;
    set_pool_flag_locked(&job->pending, LIVE_REQUEST);
    publish_requests_locked();
    notify_main_locked();
}

/* The session can inspect the jobs' DLLs after it has closed reads.
   A worker parked for GC can still be inside an extension. */
attribute_hidden int R_live_dll_busy(DllInfo *dll)
{
    for (RTTask *task = all_tasks; task; task = task->next) {
        RLiveJob *job = &task->job;
        if (!job->libraries) continue;
        for (size_t i = 0; i < job->library_count; ++i)
            if (job->libraries[i] == dll) return 1;
    }
    return 0;
}

static bool can_collect(void)
{
    return !servicing && R_GCEnabled && !R_in_gc && !shutting_down;
}

attribute_hidden void R_live_reject_answer(RTTask *task, RLiveLimit limit)
{
    task->limit = limit;
    task->job.result = task->job.box = NULL;
    task->outcome = RT_FAILED;
    RTMap *map = task->map;
    if (!map) return;
    pthread_mutex_lock(&pool_mutex);
    map->entry.limit = limit;
    map->failed = true;
    close_map_locked(map);
    for (RTTask *p = map->runners; p; p = p->next_sibling)
        cancel_task_locked(p);
    pthread_mutex_unlock(&pool_mutex);
}

static void publish_live(RTTask *task)
{
    RLiveJob *job = &task->job;
    RLiveLimit limit = R_live_adopt(job);
    if (limit && can_collect()) {
        /* Session allocations can use the worker's original budget.
           Keep the answer pending for the next pressure collection. */
        pthread_mutex_lock(&pool_mutex);
        task->queue_next = handoffs.head;
        if (handoffs.head) handoffs.head->queue_previous = task;
        else handoffs.tail = task;
        handoffs.head = task;
        gc_requested = true;
        pthread_mutex_unlock(&pool_mutex);
        return;
    }
    if (limit) R_live_reject_answer(task, limit);
    if (task->limit && !task->map) {
        free(task->error);
        task->error = malloc(RT_ERROR_SIZE);
        if (task->error) R_live_limit_message(task->error, task->limit);
    }
    for (SEXP p = job->forcing; p != R_NilValue; p = CDR(p))
        if (PRSEEN(CAR(p)) == 1) SET_PRSEEN(CAR(p), 2);
    job->forcing = R_NilValue;
    if (task->map) {
        /* No independent handle can read a map result. Keep the
           returned value rooted here until the caller consumes it. */
        job->box = task->handle ? job->result : NULL;
    } else if (job->box) {
        if (job->has_warnings) {
            SET_VECTOR_ELT(job->box, 1, CDR(job->result));
            job->result = CAR(job->result);
        }
        MARK_NOT_MUTABLE(job->result);
        SET_VECTOR_ELT(job->box, 0, job->result);
    }
    free(job->libraries);
    job->libraries = NULL;
    completed_requests += job->requests;
    completed_session_requests += job->session_requests;
    worker_pages += job->new_pages;
    worker_collections += job->collections;
    worker_vector_reuses += job->vector_reuses;
    if (!task->map) --R_live_jobs;
    pthread_mutex_lock(&pool_mutex);
    finish_task_locked(task);
    pthread_mutex_unlock(&pool_mutex);
}

static bool collection_pending(void)
{
    return atomic_load_explicit(&gc_requested, memory_order_acquire) ||
        R_live_shared_gc_due();
}

/* A finalizer can wait for a future that needs the requester's slot,
   a session reply or publication of its result. Retry only finalizers
   that would have run while one of those operations was blocked. */
static bool deferred_finalizers;

attribute_hidden bool R_live_defer_finalizers(void)
{
    if (!servicing && !reaping) return false;
    deferred_finalizers = true;
    return true;
}

static void run_deferred_finalizers(void)
{
    if (!deferred_finalizers || servicing || reaping) return;
    deferred_finalizers = false;
    R_RunPendingFinalizers();
}

static void reap_main(void)
{
    /* Submitting a job or reading a completed future often needs no
       session work. A later arrival still signals the session. */
    if (!publication_pending && !session_flags.requests &&
        !collection_pending() && !deferred_finalizers) return;
    if (pool_inherited) return;
    if (R_live_writer && !shutting_down) return;
    if (reaping) return;
    reaping = 1;
    R_live_service();
    for (;;) {
        /* Completed allocations can arrive throughout this drain.
           Between publications every task has its permanent roots.
           Leave publication before collecting or running finalizers. */
        if (collection_pending() && can_collect()) {
            reaping = 0;
            R_live_collect_shared();
            reaping = 1;
        }
        pthread_mutex_lock(&pool_mutex);
        RTTask *task = handoffs.head;
        if (task) {
            dequeue_locked(&handoffs, task);
            if (task->outcome == RT_CANCELLED || !task->job.result ||
                (!task->handle && !task->consumers))
                task->job.box = NULL;
            pthread_mutex_unlock(&pool_mutex);
            publish_live(task);
        } else if ((task = reap_tasks)) {
            reap_tasks = task->reap_next;
            *task->previous = task->next;
            if (task->next) task->next->previous = task->previous;
            --live_tasks;
            char *message = task->error;
            if (task->map) {
                drop_map_locked(task->map);
                if (task == &task->worker->runner) {
                    task->map = NULL;
                    task = NULL;
                }
            }
            pthread_mutex_unlock(&pool_mutex);
            free(message);
            free(task);
        } else {
            set_pool_flag_locked(&publication_pending, 0);
            pthread_mutex_unlock(&pool_mutex);
            break;
        }
    }
    reaping = 0;
    run_deferred_finalizers();
}

static void drain_notifications(void *unused)
{
    if (pool_inherited) return;
    /* Leave the pipe readable until deferred lookups can be serviced. */
    if (R_live_writer) return;
    (void) unused;
    pthread_mutex_lock(&pool_mutex);
    if (notification_pending) {
        unsigned char byte;
        ssize_t count;
        do { count = read(notification_pipe[0], &byte, 1); }
        while (count < 0 && errno == EINTR);
        notification_pending = false;
    }
    pthread_mutex_unlock(&pool_mutex);
    reap_main();
    /* One descriptor notification can cover several children awaiting
       arguments. Worker maps register under the same lock. */
    if (!R_live) {
        pthread_mutex_lock(&pool_mutex);
        while (argument_requests && service_argument_locked(NULL)) {}
        pthread_mutex_unlock(&pool_mutex);
    }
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
    for (int i = 0; i < count; ++i)
        set_pool_flag_locked(&jobs[i]->pending, LIVE_IDLE);
    pthread_cond_broadcast(&live_wake);
    pthread_mutex_unlock(&pool_mutex);
}

/* An ordinary DLL can depend on the OS thread and stack that initialized
   it. Lend the calling interpreter to the host for just the operation.
   The caller and every other worker stay parked. */
typedef struct RLiveHostCall {
    SEXP (*invoke)(void *);
    void *data;
    RLiveStreams *streams, *session_streams;
    RLiveInterpreter *session;
    bool native;
    SEXP value;
    RCNTXT *target;
    int mask;
    bool failed;
} RLiveHostCall;

/* Stop a nonlocal exit at the C stack boundary. As in R_UnwindProtect,
   remember the continuation and finish unwinding on the caller's stack.
   Installing this boundary must not allocate before a foreign call. */
static void host_boundary(RLiveHostCall *call)
{
    RCNTXT boundary;
    begincontext(&boundary, CTXT_UNWIND, R_NilValue, R_GlobalEnv,
                 R_BaseEnv, R_NilValue, R_NilValue);
    if (SETJMP(boundary.cjmpbuf)) {
        call->target = boundary.jumptarget;
        call->mask = boundary.jumpmask;
        call->value = R_ReturnedValue;
        boundary.jumptarget = NULL;
    }
    else call->value = call->invoke(call->data);
    /* The host is still using the worker's protection stack. Another
       callback can collect before the worker receives this reply. */
    PROTECT(call->value);
    endcontext(&boundary);
}

static void serve_host_call(RLiveJob *job)
{
    RLiveHostCall *call = job->host_call;
    RLiveInterpreter *c = job->interpreter;
    call->session_streams = R_live_streams;
    ++job->host_calls;
    ++host_calls;
    R_thread_native_scope *parent = R_thread_native_parent;
    jmp_buf escape;

    c->start = R_CStackStart;
    c->cstack = R_CStackLimit;
    c->oldlimit = 0;
    c->escape = &escape;
    R_thread_native_parent = NULL;
    R_live_streams = call->streams;
    R_live = c;
    R_live_heap = job->promoted ? NULL : c->heap;
    if (setjmp(escape)) call->failed = true;
    else host_boundary(call);
    R_live_heap = NULL;
    R_live = NULL;
    R_live_streams = call->session_streams;
    if (!job->promoted) R_live_publish_preserved(job);
    R_thread_native_parent = parent;
}

static bool map_argument(RLiveJob *job)
{
    return job->map && job->mode == LIVE_PROMISE &&
        R_live_map_dot(job->dots, job->env);
}

/* Passing ... through a call wraps each supplied promise in another
   promise. After FUN shares its frame, a binding lookup can encounter
   the wrapper before the evaluator reaches the original argument. */
static bool forwarded_map_argument(SEXP promise, SEXP dots)
{
    for (SEXP p = promise; TYPEOF(p) == PROMSXP; p = PRCODE(p))
        if (R_live_map_dot(dots, p)) return true;
    return false;
}

/* The registry is stable under the pool lock or with exclusive access.
   Match the promise itself, since a shared closure can outlive its map. */
static RLiveArguments *argument_scope(RTTask *task, SEXP promise)
{
    for (RLiveArguments *args = active_arguments; args; args = args->next)
        if (args->owner != task && !R_LIVE_PRIVATE(args->dots) &&
            forwarded_map_argument(promise, args->dots))
            return args;
    return NULL;
}

/* A promoted job and a host callback can ask the session directly.
   Other workers cannot resume until this invocation releases them. */
attribute_hidden SEXP R_live_exclusive_argument(SEXP promise)
{
    RLiveArguments *args = argument_scope(R_live->job->task, promise);
    if (!args) return NULL;
    if (args->owner) {
        /* A wrapper can still be unforced after its owner evaluated
           the original argument. Reading the cached value is local. */
        for (SEXP p = promise; TYPEOF(p) == PROMSXP; p = PRCODE(p))
            if (PROMISE_IS_EVALUATED(p)) return NULL;
        error("cannot force a map argument on another worker with exclusive access");
    }
    return R_live_lookup(promise, R_DotsSymbol, LIVE_CALLER_ARGUMENT);
}

static SEXP force_map_argument(void *data)
{
    RTArgument *request = data;
    return eval(request->promise, R_GlobalEnv);
}

static SEXP map_argument_error(SEXP condition, void *data)
{
    RTArgument *request = data;
    request->error = true;
    return condition;
}

static void resolve_map_argument(RTArgument *request)
{
    SEXP value = request->catch_errors ?
        R_tryCatchError(force_map_argument, request, map_argument_error, request) :
        force_map_argument(request);
    /* A worker that caught an error can return a private condition.
       Transfer it before installing it in the requesting job. */
    if (R_private_heap() && R_LIVE_PRIVATE(value)) {
        R_live->job->value = value;
        value = R_live_lookup(R_NilValue, R_DotsSymbol, LIVE_ARGUMENT_RESULT);
    }
    MARK_NOT_MUTABLE(value);
    request->value = value;
}

static void resolve_host_argument(void *data)
{
    RLiveJob *job = data;
    RTArgument request = { .promise = job->env, .catch_errors = true };
    resolve_map_argument(&request);
    job->value = request.value;
    if (request.error) job->mode = LIVE_ARGUMENT_ERROR;
}

typedef struct {
    RTArgument *request;
    RLiveStreams *streams;
} RTArgumentCall;

static SEXP resolve_nested_argument(void *data)
{
    RTArgumentCall *call = data;
    R_live_streams = call->request->scope->streams;
    resolve_map_argument(call->request);
    return R_NilValue;
}

static void finish_nested_argument(void *data)
{
    RTArgumentCall *call = data;
    R_live_streams = call->streams;
    pthread_mutex_lock(&pool_mutex);
    reply_argument_locked(call->request);
    pthread_mutex_unlock(&pool_mutex);
}

/* Different sequences of ... wrappers and local names can forward the
   same promise. Check each link afresh in case a name was rebound. */
typedef enum { ARG_READY, ARG_PENDING, ARG_RETRY } RTArgumentState;
static RTArgumentState argument_state(RTArgument *request, RTTask *owner)
{
    SEXP p = request->promise, checkpoint = NULL;
    bool names = owner || R_PendingPromises != request->scope->pending;
    for (unsigned int depth = 1; TYPEOF(p) == PROMSXP; ++depth) {
        /* A cycle of defaults belongs to the evaluator. Remember one
           promise at doubled depths, as in missing_chain. */
        if (p == checkpoint) return ARG_READY;
        if ((depth & (depth - 1)) == 0) checkpoint = p;
        if (owner && !R_live_watch_promise(&owner->job, p)) return ARG_RETRY;
        bool pending = PRSEEN(p) == 1;
        SEXP next = R_NilValue;
        if (!pending && !PROMISE_IS_EVALUATED(p))
            next = names ? R_live_argument_binding(p) : PRCODE(p);
        if (owner) R_live_leave_promise(&owner->job);
        if (!pending) {
            p = next;
            continue;
        }
        /* Search the caller's stacks only once, at the first active
           promise. A force already active on map entry is recursive. */
        if (!owner) {
            for (RPRSTACK *s = request->scope->pending; s; s = s->next)
                if (s->promise == p) return ARG_READY;
            return ARG_PENDING;
        }
        for (RTLocalArgument *a = owner->forcing; a != request->scope->forcing;
             a = a->previous)
            if (a->promise == p) return ARG_PENDING;
        /* A worker force begun before publication is also on the
           ordinary pending stack, even after the promise is shared. */
        for (RPRSTACK *s = R_PendingPromises; s && s != request->scope->pending;
             s = s->next)
            if (s->promise == p) return ARG_PENDING;
        return ARG_READY;
    }
    return ARG_READY;
}

static bool service_argument_locked(RTMap *map)
{
    RTTask *owner = R_live ? R_live->job->task : NULL;
    if (owner) {
        if (owner->job.promoted || R_live_on_host() || atomic_load(&owner->cancel))
            return false;
    } else if (!map && (servicing || R_live_writer)) return false;
    RTArgument *request;
    for (request = argument_requests; request; request = request->next) {
        if (!request->scope || request->started || request->scope->owner != owner)
            continue;
        /* Cancellation wakes the requester. It may still be queued for
           a slot when the owner polls, including from a native callback. */
        if (atomic_load(&request->task->cancel)) continue;
        if (map && request->map == map) break;
        if (owner && owner->forcing == request->scope->forcing &&
            R_PendingPromises == request->scope->pending) break;
        if (owner && !owner->worker->reading &&
            !try_start_lookups(owner->worker, true)) {
            /* A writer needs the pool lock to reopen reads. Recheck
               the wait condition and the queue after dropping it. */
            pthread_mutex_unlock(&pool_mutex);
            start_lookups(&owner->job);
            pthread_mutex_lock(&pool_mutex);
            end_lookups_locked(owner->worker);
            return true;
        }
        RTArgumentState state = argument_state(request, owner);
        if (state == ARG_READY) break;
        if (state == ARG_RETRY) {
            end_lookups_locked(owner->worker);
            return true;
        }
    }
    if (owner) end_lookups_locked(owner->worker);
    if (!request) return false;
    request->started = true;
    pthread_mutex_unlock(&pool_mutex);
    if (map && request->map == map) {
        /* On unwind release_map cancels the requesting runner. */
        resolve_map_argument(request);
        pthread_mutex_lock(&pool_mutex);
        reply_argument_locked(request);
    } else {
        /* A nested wait may have unrelated handlers. Deliver errors
           to the requester and resume it even on a nonlocal exit. */
        request->catch_errors = true;
        RTArgumentCall call = { request, R_live_streams };
        R_ExecWithCleanup(resolve_nested_argument, &call, finish_nested_argument, &call);
        pthread_mutex_lock(&pool_mutex);
    }
    return true;
}

static void serve_request(RLiveJob *job)
{
    if (job->mode == LIVE_HOST_CALL) {
        serve_host_call(job);
        return;
    }
    /* Namespace initialization can register methods and initialize
       native libraries. Keep these hooks on the host thread. */
    if (job->mode == LIVE_NAMESPACE) R_live_pause(LIVE_PAUSE_NATIVE);
    /* The session can be waiting inside a serial map when a host
       callback or promoted input first needs an outer argument.
       The exclusive handoff keeps the calling map open. Restore the
       interrupted stream even if the argument jumps. */
    bool argument = job->mode == LIVE_CALLER_ARGUMENT;
    /* A name resolves at its binding. For ..n, ddfindVar first
       selects the promise in ... and then asks for its value. */
    bool lookup = job->mode == LIVE_VALUE || job->mode == LIVE_PROMISE;
    RLiveStreams *streams = R_live_streams;
    if (argument) R_live_streams = argument_scope(job->task, job->env)->streams;
    if (!R_ToplevelExec(argument ? resolve_host_argument : R_live_resolve, job))
        job->failure = "session could not resolve";
    if (lookup && job->mode == LIVE_FORCE && !job->failure) {
        /* Report a direct forwarding step while the session still
           owns this lookup. */
        RTLocalArgument *a = job->task->forcing;
        job->length = a && R_live_argument_binding(a->promise) == job->value;
    }
    if (argument) R_live_streams = streams;
    if (job->mode == LIVE_NAMESPACE) R_live_resume();
}

/* The host can run ordinary package code with the caller's private
   pages. Transfer ownership only when an operation needs the session
   heap, including one reached inside the foreign call. */
static bool promote(RLiveJob *job, RLiveInterpreter *session)
{
    if (!R_live_promote(job, session)) return false;
    job->promoted = true;
    ++promoted_jobs;
    return true;
}

static void grant_exclusive(RLiveJob *job)
{
    RLiveInterpreter session;
    R_live_pause(LIVE_PAUSE_NATIVE);
    RLiveHostCall *call = job->host_call;
    bool granted = (call && call->native) || promote(job, &session);
    if (granted && !job->host_calls) ++exclusive_jobs;
    if (granted && call) {
        call->session = &session;
        serve_host_call(job);
    }
    pthread_mutex_lock(&pool_mutex);
    set_pool_flag_locked(&job->pending, LIVE_IDLE);
    /* A short host call releases all workers together in R_live_resume.
       After promotion only this worker may run until the input ends. */
    if (job->promoted) pthread_cond_broadcast(&live_wake);
    while (job->promoted && job->task->state == RT_RUNNING) {
        if (job->pending == LIVE_REQUEST) {
            /* The worker has yielded with its roots still on its stack.
               The host can service the request without releasing peers. */
            pthread_mutex_unlock(&pool_mutex);
            serve_request(job);
            pthread_mutex_lock(&pool_mutex);
            set_pool_flag_locked(&job->pending, LIVE_IDLE);
            pthread_cond_broadcast(&live_wake);
        } else pthread_cond_wait(&main_wake, &pool_mutex);
    }
    pthread_mutex_unlock(&pool_mutex);
    job->suspended = NULL;
    R_live_resume();
}

static void service_shared_gc(void)
{
    /* ALTREP callbacks temporarily inhibit GC. Keep pressure pending
       until they restore the ordinary collection state. */
    if (pool_started && !reaping && can_collect() &&
        collection_pending() && !pool_inherited)
        R_live_collect_shared();
}

attribute_hidden void R_live_service(void)
{
    if (R_live || R_live_writer) return;
    service_shared_gc();
    if (atomic_load_explicit(&publication_pending, memory_order_acquire) &&
        !reaping) reap_main();
    if (!atomic_load_explicit(&session_flags.requests, memory_order_acquire) ||
        servicing || pool_inherited) return;
    servicing = 1;
    pthread_mutex_lock(&pool_mutex);
    RLiveJob *list = requests;
    requests = NULL;
    publish_requests_locked();
    pthread_mutex_unlock(&pool_mutex);
    /* Each worker has at most one outstanding request. Waking the whole
       pool after every reply would send the first readers back to the
       queue while the session was still busy with the rest. */
    RLiveJob *done[RT_MAX_WORKERS];
    int count = 0;
    while (list) {
        RLiveJob *job = list;
        list = job->next;
        if (job->mode == LIVE_EXCLUSIVE || job->mode == LIVE_HOST_CALL) {
            grant_exclusive(job);
            continue;
        }
        serve_request(job);
        done[count++] = job;
    }
    if (count) finish_requests(done, count);
    servicing = 0;
    run_deferred_finalizers();
    service_shared_gc();
}

/* Only the session changes tables_closed. Sequential consistency here
   pairs the reader's announcement and gate check with the writer's
   close and scan. At least one side must observe the other. Once the
   caller is asleep, a reader can retain its slot across many reads. */
attribute_hidden void R_live_close_reads(void)
{
    ++table_updates;
    tables_closed = 1;
    for (int i = 0; i < worker_count; ++i) {
        RTWorker *worker = &workers[i];
        if (!worker->reading) continue;
        pthread_mutex_lock(&pool_mutex);
        if (worker->reading) {
            /* Let a short lookup finish before sleeping. Start each
               poll at four microseconds to limit the cost when the
               reader cannot run. */
            int spin = 4;
            poll_locked(&worker->reading, &spin);
            while (worker->reading) pthread_cond_wait(&readers_done, &pool_mutex);
        }
        pthread_mutex_unlock(&pool_mutex);
    }
}

attribute_hidden void R_live_open_reads(void)
{
    tables_closed = 0;
    if (table_waiters) {
        pthread_mutex_lock(&pool_mutex);
        pthread_cond_broadcast(&live_wake);
        pthread_mutex_unlock(&pool_mutex);
    }
}

/* A promise is the only mutable part of a binding read that changes
   on nearly every call, even when no shared frame changes. Announce
   the particular promise on both sides. Only a simultaneous access to
   that same promise needs the ordinary writer protocol. */
attribute_hidden bool R_live_watch_promise(RLiveJob *job, SEXP p)
{
    RTWorker *worker = job->task->worker;
    worker->promise = p;
    if (changing_promise != p) return true;
    worker->promise = NULL;
    return false;
}

attribute_hidden void R_live_leave_promise(RLiveJob *job)
{
    atomic_store_explicit(&job->task->worker->promise, NULL, memory_order_release);
}

attribute_hidden bool R_live_start_promise_write(SEXP p)
{
    changing_promise = p;
    for (int i = 0; i < worker_count; ++i)
        if (workers[i].promise == p) {
            R_live_close_reads();
            return true;
        }
    return false;
}

attribute_hidden void R_live_finish_promise_write(bool closed)
{
    atomic_store_explicit(&changing_promise, NULL, memory_order_release);
    if (closed) R_live_open_reads();
}

static void end_lookups_locked(RTWorker *worker)
{
    if (!worker->reading) return;
    worker->reading = 0;
    if (tables_closed) pthread_cond_signal(&readers_done);
}

static R_INLINE void end_lookups(RTWorker *worker)
{
    worker->reading = 0;
    if (tables_closed) {
        pthread_mutex_lock(&pool_mutex);
        pthread_cond_signal(&readers_done);
        pthread_mutex_unlock(&pool_mutex);
    }
}

/* Skip the announcement if a writer already owns the tables. The
   second check pairs with the writer's scan in R_live_close_reads. */
static R_INLINE bool try_start_lookups(RTWorker *worker, bool locked)
{
    if (tables_closed) return false;
    worker->reading = 1;
    if (!tables_closed) return true;
    if (locked) end_lookups_locked(worker);
    else end_lookups(worker);
    return false;
}

/* A collision is a wait for a writer, never a request to evaluate a
   lookup on the session. Park outside the read section so a collection
   or a native call nested in the update can still stop all workers. */
static void start_lookups(RLiveJob *job)
{
    RTWorker *worker = job->task->worker;
    while (!try_start_lookups(worker, false)) {
        pthread_mutex_lock(&pool_mutex);
        --live_readers;
        ++table_waiters;
        pthread_cond_signal(&main_wake);
        /* One binding replacement can reopen the table before this
           reader would get to sleep. Wait outside the reader set. */
        if (tables_closed && !live_paused)
            poll_locked(&tables_closed, &worker->spin);
        while (live_paused || (tables_closed && !atomic_load(&job->task->cancel)))
            pthread_cond_wait(&live_wake, &pool_mutex);
        --table_waiters;
        ++live_readers;
        pthread_mutex_unlock(&pool_mutex);
        if (atomic_load(&job->task->cancel))
            R_live_fail("background computation cancelled");
    }
}

/* GC and session requests stop the whole worker. Ordinary future
   waits instead suspend just the calling stack. */
static void park_locked(RLiveJob *job)
{
    end_lookups_locked(job->task->worker);
    --live_readers;
    set_pool_flag_locked(&session_flags.progress, PROGRESS_READY);
    pthread_cond_signal(&main_wake);
    /* A binding update can finish before a condition wait goes to
       sleep. Release reader access first so GC can proceed throughout
       the poll. Always recheck the reply and pause under the lock. */
    if (job->pending == LIVE_REQUEST && !live_paused)
        poll_locked(&job->pending, &job->task->worker->spin);
    while ((live_paused && !job->promoted) || job->pending)
        pthread_cond_wait(&live_wake, &pool_mutex);
    ++live_readers;
}

attribute_hidden double R_live_time(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec * 1e-9;
}

/* Give the writer its turn before doing anything else with the value.
   Only retain permission across reads while the session is waiting. */
static R_INLINE void finish_lookup(RTWorker *worker)
{
    if (!atomic_load_explicit(&session_waiting, memory_order_relaxed))
        end_lookups(worker);
}

static R_INLINE void checkpoint(RLiveJob *job)
{
    RTTask *task = job->task;
    if (job->promoted || R_live_on_host()) {
        if (R_interrupts_pending || atomic_load(&task->cancel))
            R_live_fail("background computation cancelled");
        /* The session is parked. Only its current owner may check and
           reset R's process-wide timer. */
        if (!R_interrupts_suspended && (cpuLimit > 0 || elapsedLimit > 0))
            R_CheckTimeLimits();
        return;
    }
    RTWorker *worker = task->worker;
    if (worker->reading) finish_lookup(worker);
    if (atomic_load_explicit(&live_paused, memory_order_relaxed)) {
        pthread_mutex_lock(&pool_mutex);
        if (live_paused) park_locked(job);
        pthread_mutex_unlock(&pool_mutex);
    }
    if (atomic_load(&task->cancel))
        R_live_fail("background computation cancelled");
}

attribute_hidden bool R_live_checkpoint(RLiveMap *map)
{
    RLiveJob *job = R_live->job;
    checkpoint(job);
    RTWorker *worker = job->task->worker;
    if (!atomic_load_explicit(&worker->yield, memory_order_relaxed) &&
        !atomic_load_explicit(&rotate, memory_order_relaxed)) return false;
    /* A package may hold a lock while polling for interrupts. Allow
       explicit waits in concurrent callbacks, but never switch here. */
    if (R_thread_native_parent || job->promoted || R_live_on_host()) return false;
    pthread_mutex_lock(&pool_mutex);
    bool yield = !live_paused && (worker->resumable.head || rotate_locked());
    if (yield) {
        end_lookups_locked(worker);
        /* A sibling inside FUN may need a later input to run. Keep a
           runner ready to claim it, but do not rotate several stacks
           on this worker just to advance the same cursor. */
        if (map && worker->claimant && worker->claimant->job.map == map) {
            pthread_mutex_unlock(&pool_mutex);
            return true;
        }
        if (map && !worker->claimant) worker->claimant = job->task;
        resume_task_locked(job->task);
    }
    pthread_mutex_unlock(&pool_mutex);
    if (yield) {
        R_live_suspend();
        checkpoint(job);
    }
    return false;
}

static void session_request(RLiveJob *job)
{
    RTTask *task = job->task;
    pthread_mutex_lock(&pool_mutex);
    if (!shutting_down && !atomic_load(&task->cancel)) {
        ++job->session_requests;
        if (job->promoted) set_pool_flag_locked(&job->pending, LIVE_REQUEST);
        else enqueue_request_locked(job);
        park_locked(job);
    }
    pthread_mutex_unlock(&pool_mutex);
}

/* The map caller can run arbitrary R code while forcing a promise,
   including wait(background(...)). Release the slot before asking
   for the value so that even a full pool can run that future. */
static void request_map_argument(RLiveJob *job)
{
    RTTask *task = job->task;
    /* A direct request already matched this map. A shared binding
       may instead forward a promise supplied to a different caller. */
    RTMap *map = task->map;
    if (map && job->mode == LIVE_FORCE &&
        !forwarded_map_argument(job->value, job->dots)) map = NULL;
    pthread_mutex_lock(&pool_mutex);
    if (atomic_load(&task->cancel)) {
        pthread_mutex_unlock(&pool_mutex);
        return;
    }
    RLiveArguments *args = map ? &map->arguments : argument_scope(task, job->value);
    if (!args) {
        pthread_mutex_unlock(&pool_mutex);
        return;
    }
    RTArgument *request = malloc(sizeof(*request));
    if (!request) {
        pthread_mutex_unlock(&pool_mutex);
        R_live_fail("cannot allocate map argument request");
    }
    *request = (RTArgument) {
        .task = task, .map = map, .scope = args, .previous = argument_tail,
        .promise = job->mode == LIVE_FORCE ? job->value : job->env,
        .catch_errors = job->interpreter->handlers != R_NilValue
    };
    *argument_tail = request;
    argument_tail = &request->next;
    if (job->mode == LIVE_FORCE) ++job->requests;
    if (!args->owner) ++job->session_requests;
    end_lookups_locked(task->worker);
    if (args->owner) {
        if (args->owner->waiting) {
            wake_waiter_locked(args->owner);
            dispatch_locked();
        } else if (args->owner->waiting_argument) wake_argument_locked(args->owner);
    } else notify_main_locked();
    set_pool_flag_locked(&session_flags.progress, PROGRESS_READY);
    pthread_cond_signal(&main_wake);
    pthread_mutex_unlock(&pool_mutex);

    /* A request stays rooted until this stack consumes the reply. The
       same worker may need to serve a child before the caller returns. */
    R_live_track(request, abandon_argument);
    pthread_mutex_lock(&pool_mutex);
    while (request->scope && !atomic_load(&task->cancel) && !job->promoted) {
        if (service_argument_locked(NULL)) continue;
        end_lookups_locked(task->worker);
        task->waiting_argument = request;
        pthread_mutex_unlock(&pool_mutex);
        R_live_suspend();
        pthread_mutex_lock(&pool_mutex);
    }
    if (request->scope) {
        pthread_mutex_unlock(&pool_mutex);
        checkpoint(job);
        error("cannot wait for an unresolved map argument with exclusive access");
    }
    job->mode = !request->started ? LIVE_FORCE :
        request->error ? LIVE_ARGUMENT_ERROR : LIVE_PROMISE;
    job->value = request->started ? request->value : request->promise;
    job->failure = NULL;
    R_live_untrack(request);
    free_argument_locked(request);
    pthread_mutex_unlock(&pool_mutex);
    if (!job->value) {
        checkpoint(job);
        error("map argument evaluation was interrupted");
    }
}

/* Build the condition in the worker's allocation area. The session
   may not have room for another allocation. */
NORET static void share_error(RLiveJob *job)
{
    job->env = job->symbol = job->value = NULL;
    errorcall(R_NilValue, "%s", job->message);
}

attribute_hidden void R_live_exclusive(void)
{
    RLiveJob *job = R_live->job;
    if (job->promoted) return;
    if (R_live_on_host()) {
        R_live_heap = NULL;
        R_live = NULL;
        promote(job, job->host_call->session);
        R_live = job->interpreter;
    }
    else {
        job->mode = LIVE_EXCLUSIVE;
        ++job->requests;
        session_request(job);
    }
    if (!job->promoted) {
        if (job->mode != LIVE_SHARE_ERROR) R_live_fail("background computation cancelled");
        R_live_heap = job->heap;
        share_error(job);
    }
    R_live_heap = NULL;
}

static SEXP host_call(SEXP (*invoke)(void *), void *data, bool native)
{
    if (R_live_on_host()) {
        if (!native) R_live_exclusive();
        return invoke(data);
    }
    RLiveHostCall call = { .invoke = invoke, .data = data, .native = native,
                           .streams = R_live_streams };
    /* Restore the worker's stack and escape target here. At shutdown
       the host can release the worker without returning from the call. */
    RLiveInterpreter *c = R_live;
    uintptr_t start = c->start, limit = c->cstack, old = c->oldlimit;
    jmp_buf *escape = c->escape;
    RPRSTACK *pending = c->pending;
    RCNTXT *context = c->global;
    RLiveJob *job = c->job;
    job->mode = LIVE_HOST_CALL;
    job->host_call = &call;
    ++job->requests;
    session_request(job);
    c->escape = escape;
    c->start = start;
    c->cstack = limit;
    c->oldlimit = old;
    job->host_call = NULL;
    if (job->promoted) R_live_heap = NULL;
    if (atomic_load(&job->task->cancel)) {
        /* A promoted worker unwinds its pending promises on cancellation.
           Leave any frames that the callback added on the host stack. */
        c->pending = pending;
        c->global = context;
        R_live_fail("background computation cancelled");
    }
    if (!native && !job->promoted) share_error(job);
    if (call.failed) longjmp(*R_live->escape, 1);
    if (call.target) R_jumpctxt(call.target, call.mask, call.value);
    checkpoint(job);
    UNPROTECT(1); /* reply protected in host_boundary */
    return call.value;
}

attribute_hidden SEXP R_live_host_call(SEXP (*invoke)(void *), void *data)
{
    return host_call(invoke, data, false);
}

attribute_hidden SEXP R_live_host_native(SEXP (*invoke)(void *), void *data)
{
    return host_call(invoke, data, true);
}

/* A callback on the host cannot enqueue work for itself. The worker
   that owns these pages and all its peers are already parked. */
static void host_request(RLiveJob *job)
{
    if (R_live_try_read(job)) return;
    /* A callback can be inside a map started after host entry. */
    RLiveStreams *streams = R_live_streams;
    R_live = NULL;
    R_live_heap = NULL;
    R_live_streams = job->host_call->session_streams;
    serve_request(job);
    R_live_streams = streams;
    R_live_heap = job->promoted ? NULL : job->heap;
    R_live = job->interpreter;
}

static void dispatch_request(RLiveJob *job, int read_attempted)
{
    if (job->promoted) {
        if (job->mode != LIVE_NAMESPACE && job->mode != LIVE_SUBMIT &&
            job->mode != LIVE_PROMISE_RESULT &&
            job->mode != LIVE_CALLER_ARGUMENT)
            R_live_fail("cannot request session work during exclusive execution");
        ++job->requests;
        if (R_live_on_host()) host_request(job);
        else session_request(job);
        checkpoint(job);
        return;
    }
    if (R_live_on_host()) {
        ++job->requests;
        host_request(job);
        checkpoint(job);
        return;
    }
    RTWorker *worker = job->task->worker;
    /* Time dispatched requests for futures. Direct reads skip this. */
    double start = job->map ? 0 : R_live_time();
    /* A session request need not wait for the tables to reopen.
       Parking still releases any read slot from an earlier lookup. */
    if (job->mode > LIVE_LAST_READ) session_request(job);
    else {
        if (!worker->reading) start_lookups(job);
        if (read_attempted || !R_live_try_read(job)) {
            if (map_argument(job)) request_map_argument(job);
            else session_request(job);
        }
    }
    ++job->requests;
    if (!job->map) {
        double elapsed = R_live_time() - start;
        if (++job->timed_requests == 1) job->first_request_seconds = elapsed;
        job->request_seconds += elapsed;
    }
    checkpoint(job);
}

attribute_hidden void R_live_request(RLiveJob *job)
{
    dispatch_request(job, 0);
}

/* Publication can make a serial worker map's own supplied argument
   visible to other jobs. Keep evaluation on its original interpreter
   and let the session change the shared promise. */
static SEXP force_local_argument(void *data)
{
    RTLocalArgument *call = data;
    if (R_live->job->length == 2)
        warningcall(R_GlobalContext->call, _("restarting interrupted promise evaluation"));
    return call->value = eval(PRCODE(call->promise), PRENV(call->promise));
}

static void finish_local_argument(void *data)
{
    RTLocalArgument *call = data;
    R_live_streams = call->streams;
    R_live->job->task->forcing = call->previous;
    R_live->job->value = call->value;
    R_live_lookup(call->promise, R_DotsSymbol, LIVE_PROMISE_RESULT);
}

static SEXP local_argument(SEXP promise, RLiveStreams *owner)
{
    SEXP value = R_live_lookup(promise, R_DotsSymbol, LIVE_PROMISE_BEGIN);
    if (value != R_UnboundValue) return value;
    if (R_live->job->length == 1)
        errorcall(R_GlobalContext->call,
                  _("promise already under evaluation: recursive default argument reference or earlier problems?"));
    RTTask *task = R_live->job->task;
    RTLocalArgument call = { promise, NULL, R_live_streams, task->forcing };
    task->forcing = &call;
    if (owner && R_live_map_dot(owner->dots, promise)) R_live_streams = owner->previous;
    return R_ExecWithCleanup(force_local_argument, &call, finish_local_argument, &call);
}

/* Each evaluation resolves the shared name anew. The session keeps
   earlier results alive independently of the binding. */
attribute_hidden SEXP R_live_lookup(SEXP env, SEXP symbol, RLiveLookup mode)
{
    RLiveJob *job = R_live->job;
    RTWorker *worker = job->task->worker;
    /* The dispatcher handles a job's first request. Later reads can
       reacquire permission without a request record or clock reads.
       A host call or a promoted job runs outside this protocol. */
    bool direct = mode <= LIVE_FUNCTION &&
        !atomic_load_explicit(&live_paused, memory_order_relaxed) &&
        !atomic_load(&job->task->cancel) &&
        (worker->reading || (job->requests && !job->promoted &&
                             !R_live_on_host() && try_start_lookups(worker, false)));
    if (direct) {
        SEXP value = R_live_read_binding(job, env, symbol, mode);
        if (value) {
            ++job->requests;
            finish_lookup(worker);
            return value;
        }
    }
    job->env = env;
    job->symbol = symbol;
    job->mode = mode;
    job->failure = NULL;
    dispatch_request(job, direct);
    if (job->mode == LIVE_SHARE_ERROR) share_error(job);
    if (job->failure && !isSymbol(symbol))
        R_live_fail("%s", job->failure);
    if (job->failure)
        R_live_fail("%s '%s' in a shared-heap worker", job->failure,
                        CHAR(PRINTNAME(symbol)));
    bool force = job->mode == LIVE_FORCE;
    RLiveStreams *owner = NULL;
    bool local = false;
    if (force) {
        /* Continue a grouped read at its current key. Each promise
           then follows the same rules as a single binding lookup. */
        if (mode == LIVE_MGET || mode == LIVE_FRAME_VALUES) {
            job->env = job->symbol = job->value = NULL;
            return NULL;
        }
        if (R_live_on_host()) {
            SEXP value = R_live_exclusive_argument(job->value);
            if (value) job->value = value;
        } else if (!job->promoted) {
            owner = R_live_streams;
            while (owner && !(owner->dots && forwarded_map_argument(job->value, owner->dots)))
                owner = owner->previous;
            if (owner) local = true;
            else {
                /* An enclosing map gets first claim on a forwarded
                   promise, even when the local lookup matched. */
                local = (mode == LIVE_VALUE || mode == LIVE_PROMISE) && job->length;
                request_map_argument(job);
                checkpoint(job);
            }
        }
    }
    SEXP value = job->value;
    if (job->mode == LIVE_ARGUMENT_ERROR) {
        PROTECT(value);
        job->env = job->symbol = job->value = NULL;
        R_signalErrorCondition(value, R_NilValue);
    }
    bool evaluate = job->mode == LIVE_FORCE;
    if (evaluate && !local) R_live_exclusive();
    job->env = job->symbol = job->value = NULL;
    if (evaluate) {
        PROTECT(value);
        value = local ? local_argument(value, owner) : eval(value, R_GlobalEnv);
        UNPROTECT(1);
    }
    if (force && mode == LIVE_FUNCTION && !isFunction(value) && value != R_MissingArg)
        return findFun(symbol, env);
    return value;
}

static void pause_readers_locked(RLivePause reason)
{
    pause_reason = reason;
    double start = R_live_time();
    live_paused = 1;
    while (live_readers) pthread_cond_wait(&main_wake, &pool_mutex);
    parked_at = R_live_time();
    park_seconds += parked_at - start;
    if (reason == LIVE_PAUSE_GC) gc_wait_seconds += parked_at - start;
}

static void resume_readers_locked(void)
{
    /* Attribute nested collections to the enclosing native call. Count
       the time to reach a checkpoint separately from the time parked. */
    double duration = R_live_time() - parked_at;
    if (pause_reason == LIVE_PAUSE_GC) gc_pause_seconds += duration;
    if (pause_reason == LIVE_PAUSE_NATIVE) native_pause_seconds += duration;
    live_paused = 0;
    pthread_cond_broadcast(&live_wake);
    dispatch_locked();
}

attribute_hidden void R_live_pause(RLivePause reason)
{
    /* A native callback may re-enter R and collect. The outermost
       pause controls admission across all nested collections. */
    if (pause_depth) {
        ++pause_depth;
        return;
    }
    if (!R_live_jobs || pool_inherited) return;
    ++pause_depth;
    pthread_mutex_lock(&pool_mutex);
    pause_readers_locked(reason);
    pthread_mutex_unlock(&pool_mutex);
}

/* No worker can change its allocation lists during adoption. */
static void adopt_worker_allocations(void)
{
    for (RTTask *task = all_tasks; task; task = task->next)
        if (task->job.pending_nodes) R_live_adopt_pending(&task->job);
    for (RTTask *task = handoffs.head; task; task = task->queue_next)
        R_live_adopt(&task->job);
}

static void close_notification_pipe(void *data)
{
    int *fds = data;
    removeInputHandler(&R_InputHandlers,
                       getInputHandler(R_InputHandlers, fds[0]));
    close(fds[0]);
    close(fds[1]);
    fds[0] = fds[1] = -1;
}

attribute_hidden void R_live_resume(void)
{
    bool paused = pause_depth != 0;
    if (paused && --pause_depth) return;
    if (pool_inherited) {
        /* parallel::mcparallel() returns from the outer native call
           before running R in the child. Detach even an idle pool.
           Its pipe can wake the child, but only the parent may drain it. */
        if (notification_pipe[0] < 0) return;
        close_notification_pipe(notification_pipe);
        /* The session can already see strings interned by workers. */
        R_live_jobs = 0;
        adopt_worker_allocations();
        return;
    }
    if (!paused) return;
    pthread_mutex_lock(&pool_mutex);
    resume_readers_locked();
    pthread_mutex_unlock(&pool_mutex);
}

/* No native frame on the session stack can access its pointers during
   a blocking wait. Do not change the nesting depth. Restore the pause
   before returning to any event, interrupt handler or R code. */
static void start_wait_locked(void)
{
    session_waiting = 1;
    if (pause_depth) resume_readers_locked();
}

static void finish_wait_locked(void)
{
    if (pause_depth) pause_readers_locked(LIVE_PAUSE_NATIVE);
    session_waiting = 0;
}

/* Only the session changes these guards. No R code may run between
   entering select and returning this permission, even on SIGINT. */
attribute_hidden void R_thread_select_wait(int entering)
{
    if (!R_live_jobs || R_thread_native_parent || R_live_writer ||
        pause_depth || pool_inherited) return;
    session_waiting = entering;
}

/* A cooperating host promises that block will return normally without
   calling R or touching R data, including pointers held by its caller. */
attribute_hidden int R_thread_host_wait(void (*block)(void *), void *data)
{
    if (R_live || !R_thread_native_parent || R_live_writer) return 0;
    if (pause_depth) {
        if (pause_depth != 1 || pause_reason != LIVE_PAUSE_NATIVE) return 0;
        pthread_mutex_lock(&pool_mutex);
        start_wait_locked();
        pthread_mutex_unlock(&pool_mutex);
        block(data);
        pthread_mutex_lock(&pool_mutex);
        finish_wait_locked();
        pthread_mutex_unlock(&pool_mutex);
    }
    else block(data);
    return 1;
}

/* Stop admission and writers before following any pointers, including
   during a young pass. A worker may already have reused its storage
   while the previous result is waiting in the completion queue. */
attribute_hidden void R_live_prepare_gc(void)
{
    R_live_pause(LIVE_PAUSE_GC);
    adopt_worker_allocations();
}

/* All workers are stopped. At a finite limit defer unpublished answers
   so that ordinary roots and aliases are accounted for first. */
attribute_hidden RLiveAnswer *R_live_visit_roots(SEXP *list, bool young, bool limited)
{
    if (pool_inherited) return NULL;
    ++joint_collections;
    if (young) ++young_collections;
    RLiveAnswer *answers = NULL;
    for (RTMap *map = all_maps; map; map = map->next) {
        if (limited && map->cursor.answer && !map->entry.limit) {
            map->pending = (RLiveAnswer){ .next = answers, .task = &map->entry,
                .map = &map->cursor, .value = map->cursor.answer };
            answers = &map->pending;
        } else R_live_mark_map(&map->cursor, list);
    }
    for (RTArgument *a = argument_requests; a; a = a->next)
        R_live_mark_argument(a->promise, a->value, list);
    /* After publication the future and any consumers own its box,
       which can itself refer back to the future. */
    for (RTTask *task = all_tasks; task; task = task->next)
        if (!terminal(task->state) || (task->map && task->job.box))
            R_live_mark_job(&task->job, list, limited && task->state == RT_PUBLISHING);
    if (!limited) return NULL;

    /* Prepend completed calls in handoff order. The collector has
       already adopted their ranges, so the run records are available. */
    for (RTTask *task = handoffs.tail; task; task = task->queue_previous) {
        RLiveJob *job = &task->job;
        if (task->outcome == RT_CANCELLED || (!task->handle && !task->consumers))
            job->result = NULL;
        if (!job->result || job->result == R_NilValue) continue;
        job->answer = (RLiveAnswer){ .next = answers, .task = task, .value = job->result };
        answers = &job->answer;
    }
    return answers;
}

static void shutdown_pool(void)
{
    if (!pool_started || pool_inherited || shutting_down) return;
    pthread_mutex_lock(&pool_mutex);
    shutting_down = 1;
    pool_limit = worker_count;
    tables_closed = 0;
    /* quit() can run inside a native callback that never returns. Release
       parked workers so they can observe cancellation and exit. */
    live_paused = 0;
    requests = NULL;
    publish_requests_locked();
    pthread_cond_broadcast(&live_wake);
    /* The session cannot finish a reply after quit(), even for a
       request already detached from the queue or made under promotion. */
    for (RTTask *task = all_tasks; task; task = task->next) {
        if (task->job.pending) set_pool_flag_locked(&task->job.pending, LIVE_IDLE);
        cancel_task_locked(task);
    }
    for (int i = 0; i < worker_count; ++i)
        wake_worker_locked(&workers[i]);
    pthread_mutex_unlock(&pool_mutex);
    for (int i = 0; i < worker_count; ++i)
        pthread_join(workers[i].thread, NULL);
    reap_main();
}

static void leave_task_locked(RTWorker *worker, RTTask *task, bool ok)
{
    RTState outcome = RT_RUNNING;
    end_lookups_locked(worker);
    if (task->job.interpreter) {
        RTTask *preferred = worker->preferred;
        worker->preferred = NULL;
        /* A collection can stop several workers between registering
           their waits and handing off their slots. Finish the pause
           before moving a request to the front, so each handoff and
           the following dispatch still share one critical section. */
        if (preferred && live_paused) park_locked(&task->job);
        if (task->waiting && preferred && preferred->state == RT_QUEUED) {
            task->handed_to = preferred;
            ++preferred->priority;
            prefer_locked(preferred);
        }
    } else {
        outcome = atomic_load(&task->cancel) ? RT_CANCELLED :
            ok ? RT_SUCCESS : RT_FAILED;
        if (task->map) {
            RTMap *map = task->map;
            --map->running;
            /* A handler may need this worker for nested work. Do not
               admit another runner until the session delivers the warning. */
            if (outcome != RT_SUCCESS || task->job.has_warnings)
                ++map->stopped;
            if (map->stopped ||
                atomic_load_explicit(&map->cursor.next, memory_order_relaxed) >= map->length)
                close_map_locked(map);
        }
        handoff_locked(task, outcome);
    }
    --live_readers;
    --active_slots;
    worker->running = false;
    if (worker->resumable.head) request_slot_locked(worker);
    if (outcome == RT_RUNNING) {
        dispatch_locked();
        pthread_cond_signal(&main_wake);
    }
    /* Below heap pressure, a map runner has no independent observers.
       Only the last success has to wake a waiting map. Deliver
       warnings, failures and individual future completions immediately. */
    else if (session_flags.progress == WAIT_MAP && task->map) {
        if (outcome != RT_SUCCESS || task->job.has_warnings || !task->map->running)
            wake_main_locked();
        else dispatch_locked();
    } else {
        wake_main_locked();
        notify_main_locked();
    }
}

/* After a call returns its stack can run the next fresh job directly.
   Leave that stack to resume a pinned call, sleep or shut down. */
static RTTask *schedule_worker(RTWorker *worker, RTTask *previous, bool reuse)
{
    bool recent_work = previous != NULL;
    bool ok = false;
    if (reuse) {
        ok = previous->job.result && !previous->job.failed;
        if (!ok) previous->error = strdup(previous->job.message);
        /* Keep two sets until the worker sleeps. The newest one is
           still executing this loop, so only evict an older one. */
        if (worker->spare) R_live_free_stacks(worker->spare);
        worker->spare = worker->stacks;
        worker->stacks = previous->stacks;
        previous->stacks = NULL;
    }
    pthread_mutex_lock(&pool_mutex);
    if (previous) leave_task_locked(worker, previous, ok);
    /* A poll can release the lock and let the session free previous. */
    RTTask *task = NULL;
    while (!shutting_down || worker->resumable.head) {
        if (reuse && worker->resumable.head) break;
        task = next_for_worker(worker);
        if (!task) {
            if (recent_work && !live_paused && worker->index < pool_limit) {
                recent_work = false;
                set_pool_flag_locked(&worker->idle, POLLING);
                poll_locked(&worker->idle, &worker->spin);
                if (!worker->idle) continue;
            }
            if (reuse) {
                set_pool_flag_locked(&worker->idle, WORKING);
                break;
            }
            if (worker->spare) {
                /* Only this worker owns the spare. Recheck the queue
                   after dropping the lock before going to sleep. */
                set_pool_flag_locked(&worker->idle, WORKING);
                pthread_mutex_unlock(&pool_mutex);
                R_live_free_stacks(worker->spare);
                worker->spare = NULL;
                pthread_mutex_lock(&pool_mutex);
                continue;
            }
            set_pool_flag_locked(&worker->idle, SLEEPING);
            pthread_cond_wait(&worker->wake, &pool_mutex);
            set_pool_flag_locked(&worker->idle, WORKING);
            continue;
        }
        worker->running = true;
        ++active_slots;
        ++live_readers;
        if (task->state == RT_QUEUED) {
            if (!task->map) dequeue_locked(&ready, task);
            task->worker = worker;
            task->state = RT_RUNNING;
            task->stacks = worker->stacks;
            worker->stacks = worker->spare;
            worker->spare = NULL;
            if (task->priority) dispatch_locked();
        } else dispatch_locked();
        break;
    }
    pthread_mutex_unlock(&pool_mutex);
    return task;
}

attribute_hidden RLiveJob *R_thread_next_job(RLiveJob *job)
{
    RTTask *task = schedule_worker(job->task->worker, job->task, true);
    return task ? &task->job : NULL;
}

static void *worker_main(void *data)
{
    RTWorker *worker = data;
    RTTask *task = NULL;
    while ((task = schedule_worker(worker, task, false))) {
        if (!task->stacks) task->stacks = R_live_new_stacks(worker->index);
        if (!task->stacks) {
            task->error = strdup("cannot allocate worker execution stacks");
            continue;
        }
        RLiveJob *parked = R_live_execute(&task->job, task->stacks);
        task = parked ? parked->task : NULL;
    }
    if (worker->stacks) R_live_free_stacks(worker->stacks);
    if (worker->spare) R_live_free_stacks(worker->spare);
    return NULL;
}

static void grow_pool(int count)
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

    for (; worker_count < count; ++worker_count) {
        RTWorker *worker = &workers[worker_count];
        worker->index = worker_count;
        status = pthread_cond_init(&worker->wake, NULL);
        if (!status) {
            status = pthread_create(&worker->thread, NULL, worker_main, worker);
            if (status) pthread_cond_destroy(&worker->wake);
        }
        if (status) break;
    }
    pthread_sigmask(SIG_SETMASK, &previous, NULL);
    if (status) error("cannot create native thread: %s", strerror(status));
}

static void resize_pool(int count)
{
    if (count > worker_count) grow_pool(count);
    if (pool_limit != count) {
        pthread_mutex_lock(&pool_mutex);
        pool_limit = count;
        dispatch_locked();
        pthread_mutex_unlock(&pool_mutex);
    }
}

/* Work may already be queued when options(threads = ...) changes.
   Do not wait for another submission to make the new slots available. */
attribute_hidden void R_thread_resize(void)
{
    if (!pool_started || pool_inherited || shutting_down) return;
    int count = configured_width();
    if (count) resize_pool(count);
}

/* A child has no workers for the inherited queues. Record this once
   before fork() returns, without taking any locks. Resuming R after
   _Fork() or a direct system call that bypasses this hook is unsupported. */
static void inherit_pool(void)
{
    pool_inherited = 1;
}

static void start_pool(void)
{
    future_tag = install("native_thread_future");
    events_tag = install("native_thread_events");
    R_thread_trust_finalizer(future_finalizer);
    R_live_init_evaluator();
    R_check_matrix_data();
    R_regex_mark_bytes(0);
    R_regex_mark_bytes(1);
    /* An R allocation above can run a finalizer that starts the pool. */
    if (pool_started) return;

    /* The event loop can reject the descriptor. Keep both ends local
       until registration succeeds so another attempt can start cleanly. */
    int fds[2];
    RCNTXT cntxt;
    begincontext(&cntxt, CTXT_CCODE, R_NilValue, R_BaseEnv, R_BaseEnv,
                 R_NilValue, R_NilValue);
    if (pipe2(fds, O_CLOEXEC | O_NONBLOCK))
        error("cannot create native thread notification pipe");
    cntxt.cend = close_notification_pipe;
    cntxt.cenddata = fds;
    addInputHandler(R_InputHandlers, fds[0], drain_notifications, XActivity);
    if (pthread_atfork(NULL, NULL, inherit_pool))
        error("cannot register native thread fork handler");
    endcontext(&cntxt);

    notification_pipe[0] = fds[0];
    notification_pipe[1] = fds[1];
    R_thread_completion_handler = drain_notifications;
    R_thread_prepare_exit = shutdown_pool;
    pool_started = 1;
    R_live_refresh_gc_budget();
}

static void initialize_pool(int count)
{
    if (R_thread_custom_connections)
        error("close custom native connections before starting background evaluation");
    if (R_thread_custom_allocations)
        error("release custom-allocated R vectors before starting background evaluation");
    if (pool_inherited)
        error("a native thread pool cannot be reused after fork");
    if (shutting_down) error("the native thread pool is shutting down");
    if (!pool_started) start_pool();
    resize_pool(count);
}

static void check_future_process(void)
{
    if (pool_inherited)
        error("a native thread future cannot be reused after fork");
}

static RTTask *future_task(SEXP future)
{
    RTTask *task = NULL;
    if (pool_started && TYPEOF(future) == EXTPTRSXP &&
        R_ExternalPtrTag(future) == future_tag)
        task = R_ExternalPtrAddr(future);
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
    if (pool_inherited) {
        if (task->event_fd >= 0) close(task->event_fd);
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
    notify_main_locked();
    pthread_mutex_unlock(&pool_mutex);
    R_ClearExternalPtr(future);
}

static SEXP new_future(void)
{
    SEXP klass = PROTECT(mkString("thread_future"));
    SEXP future = PROTECT(R_MakeExternalPtr(NULL, future_tag, R_NilValue));
    R_live_init_object(future);
    classgets(future, klass);
    R_RegisterCFinalizerEx(future, future_finalizer, TRUE);
    UNPROTECT(2);
    return future;
}

/* Do not force a delayed binding or invoke an active binding just to
   decide whether a bare name designates a zero-argument closure. */
attribute_hidden SEXP R_thread_named_closure(SEXP expr, SEXP env)
{
    if (TYPEOF(expr) != SYMSXP || DDVAL(expr)) return R_NilValue;
    for (; env != R_EmptyEnv; env = ENCLOS(env)) {
        /* Inspect the kind and the value together on a shared frame. */
        if (R_borrowed(env)) return R_live_lookup(env, expr, LIVE_NAMED_CLOSURE);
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

static void init_call(RLiveJob *job, SEXP call, SEXP policy, RLiveSeed seed)
{
    job->native_policy = policy;
    job->seed = seed;
    job->call = call;
    job->forcing = R_NilValue;
    job->expressions = R_Expressions;
    job->partial_args = R_warn_partial_match_args;
    job->partial_dollar = R_warn_partial_match_dollar;
    job->partial_attr = R_warn_partial_match_attr;
    job->matprod = R_Matprod;
    job->pcre_limit = R_PCRE_limit_recursion;
    strcpy(job->outdec, OutDec);
}

static SEXP submit_call(SEXP fun, SEXP values, RTTask *parent, RLiveJob *caller)
{
    if (R_live_writer)
        error("cannot share values during an in-place replacement");
    initialize_pool(R_thread_width());
    if (!caller) reap_main();
    SEXP future = PROTECT(new_future());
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
    SEXP box = PROTECT(allocVector(VECSXP, 2));
    R_SetExternalPtrProtected(future, box);
    SEXP policy = PROTECT(R_live_native_policy());
    RLiveSeed seed = caller ? caller->seed : R_live_reserve_rng();
    RTTask *task = calloc(1, sizeof(*task));
    if (!task) error("cannot allocate native thread task");
    RLiveJob *job = &task->job;
    if (parent) {
        task->parent = parent;
        job->parent_box = parent->job.box;
    }
    job->task = task;
    init_call(job, call, policy, seed);
    job->box = box;
    task->handle = 1;
    task->event_fd = -1;
    atomic_init(&task->cancel, 0);
    R_SetExternalPtrAddr(future, task);
    ++R_live_jobs;
    /* The outer native scope may have started with no jobs.
       Close admission before queueing its first one. */
    if (R_thread_native_parent && !pause_depth) R_live_pause(LIVE_PAUSE_NATIVE);
    pthread_mutex_lock(&pool_mutex);
    register_task_locked(task);
    schedule_task_locked(task);
    pthread_mutex_unlock(&pool_mutex);
    UNPROTECT(5);
    return future;
}

/* The caller is parked. Its closure and supplied arguments have joined
   the session heap, including any captured frames and pending promises. */
attribute_hidden SEXP R_live_submit(void *data)
{
    RLiveJob *caller = data;
    RTTask *parent = caller->env == R_NilValue ? NULL : future_task(caller->env);
    return submit_call(CAR(caller->value), CDR(caller->value), parent, caller);
}

static SEXP submit_future(SEXP call, SEXP fun, SEXP values, SEXP predecessor)
{
    RTTask *parent = predecessor ? get_future(predecessor) : NULL;
    if (TYPEOF(fun) != CLOSXP && TYPEOF(fun) != BUILTINSXP)
        error("expected a closure or builtin for background evaluation");
    if (!R_live) return submit_call(fun, values, parent, NULL);
    RLiveJob *job = R_live->job;
    job->seed = R_live_reserve_rng();
    job->value = CONS(fun, values);
    SEXP result = PROTECT(R_live_lookup(parent ? predecessor : R_NilValue,
                                        R_NilValue, LIVE_SUBMIT));
    if (inherits(result, "error")) R_signalErrorCondition(result, call);
    UNPROTECT(1);
    return result;
}

SEXP attribute_hidden do_thread_background(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    SEXP expr = CAR(args), env = CADR(args), values = CADDR(args);
    if (TYPEOF(env) != ENVSXP) error("'envir' must be an environment");
    SEXP fun = length(values) ? eval(expr, env) : R_thread_named_closure(expr, env);
    /* An expression gets its own frame with the supplied lexical parent. */
    if (!length(values) && fun == R_NilValue)
        fun = mkCLOSXP(R_NilValue, expr, env);
    PROTECT(fun);
    SEXP result = submit_future(call, fun, values, NULL);
    UNPROTECT(1);
    return result;
}

SEXP attribute_hidden do_thread_then(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    return submit_future(call, CADR(args), CADDR(args), CAR(args));
}

static SEXP task_status(RTState state, int name)
{
    static const char *const names[] =
        {"queued", "running", "running", "succeeded", "failed", "cancelled"};
    return name ? mkString(names[state]) : ScalarLogical(terminal(state));
}

static void wait_for_progress(bool map)
{
    if (servicing && pause_depth) {
        pthread_mutex_unlock(&pool_mutex);
        error("cannot wait for unresolved futures during exclusive execution");
    }
    if (R_live_writer) {
        pthread_mutex_unlock(&pool_mutex);
        error("cannot block during an in-place replacement");
    }
    if (reaping && publication_pending) {
        pthread_mutex_unlock(&pool_mutex);
        error("cannot block during publication of a background result");
    }
    if (!requests && !publication_pending) {
        static int spin;
        set_pool_flag_locked(&session_flags.progress, map ? WAIT_MAP : WAIT_FUTURE);
        start_wait_locked();
        poll_locked(&session_flags.progress, &spin);
        if (session_flags.progress) do {
            condition_wait(&main_wake);
            /* An idle interrupt poll need not interrupt a read. Hand
               control back for an interrupt, event hook or time limit. */
        } while (session_flags.progress == WAIT_MAP && !R_interrupts_pending &&
                 !ptr_R_ProcessEvents && !R_thread_has_polled_events() &&
                 cpuLimit <= 0 && elapsedLimit <= 0);
        set_pool_flag_locked(&session_flags.progress, PROGRESS_READY);
        finish_wait_locked();
    }
    pthread_mutex_unlock(&pool_mutex);
    R_CheckUserInterrupt();
    R_live_service();
}

/* The owning future or map holds the result until this call returns. */
static SEXP read_result(SEXP call, RTTask *task)
{
    RTState state = task->state;
    if (state == RT_CANCELLED || !task->job.box) {
        SEXP condition;
        if (state == RT_CANCELLED)
            condition = PROTECT(R_makeErrorCondition(call, "thread_error", "thread_cancelled",
                                  0, "background evaluation was cancelled"));
        else if (task->job.map)
            condition = PROTECT(R_makeErrorCondition(call, "thread_error", NULL,
                                  0, "%s", task_error(task)));
        else {
            const char *kind = task->dependency_failed ? "thread_dependency_error" : NULL;
            condition = PROTECT(R_makeErrorCondition(call, "thread_error", kind,
                                  0, "background evaluation failed: %s", task_error(task)));
        }
        R_signalErrorCondition(condition, call);
    }
    SEXP box = PROTECT(task->job.box);
    Rboolean visible = task->job.visible;
    SEXP value;
    if (task->map) {
        /* The map's completion queue has a single consumer. */
        value = task->job.has_warnings ? CAR(box) : box;
        if (task->job.has_warnings) {
            SEXP warnings = CDR(box);
            for (R_xlen_t i = 0; i < XLENGTH(warnings); i++)
                R_signalWarningCondition(VECTOR_ELT(warnings, i));
        }
    } else {
        /* Cache first. A warning handler can wait on this same future
           or leave by a nonlocal exit. Only the session delivers warnings. */
        if (!R_live && VECTOR_ELT(box, 1) != R_NilValue) {
            SEXP warnings = PROTECT(VECTOR_ELT(box, 1));
            SET_VECTOR_ELT(box, 1, R_NilValue);
            for (R_xlen_t i = 0; i < XLENGTH(warnings); i++)
                R_signalWarningCondition(VECTOR_ELT(warnings, i));
            UNPROTECT(1);
        }
        value = R_private_heap() ? R_live_lookup(box, R_NilValue, LIVE_WAIT) :
            VECTOR_ELT(box, 0);
    }
    if (state == RT_FAILED) {
        if (XLENGTH(value) > 1 && isLanguage(VECTOR_ELT(value, 1)))
            call = VECTOR_ELT(value, 1);
        R_signalErrorCondition(value, call);
    }
    R_Visible = visible;
    UNPROTECT(1);
    return value;
}

SEXP attribute_hidden do_thread_status(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    RTTask *task = get_future(CAR(args));
    if (!R_live) reap_main();
    pthread_mutex_lock(&pool_mutex);
    if (argument_requests) service_argument_locked(NULL);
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
    if (pending) {
        cancel_task_locked(task);
        notify_main_locked();
    }
    pthread_mutex_unlock(&pool_mutex);
    if (pending && !R_live && publication_pending) reap_main();
    return ScalarLogical(pending);
}

/* Called with pool_mutex held. */
static R_xlen_t first_completed(RTTask **tasks, R_xlen_t n)
{
    R_xlen_t first = -1;
    for (R_xlen_t i = 0; i < n; ++i) {
        if (terminal(tasks[i]->state) &&
            (first < 0 || tasks[i]->sequence < tasks[first]->sequence))
            first = i;
    }
    return first;
}

/* Completion and subscription share a lock. The protected handles and
   the registration storage stay with the parked stack. Recheck once on
   resumption to select the first completion and its first occurrence. */
static R_xlen_t worker_wait(RLiveJob *job, RTTask **tasks, R_xlen_t n)
{
    RTTask *caller = job->task;
    RTWait one;
    RTWait *entries = n == 1 ? &one : (RTWait *) R_alloc(n, sizeof(*entries));
    pthread_mutex_lock(&pool_mutex);
    R_xlen_t first = first_completed(tasks, n);
    while (first < 0 && !job->promoted && !R_live_on_host() &&
           !atomic_load(&caller->cancel)) {
        if (argument_requests && service_argument_locked(NULL)) {
            first = first_completed(tasks, n);
            continue;
        }
        RTWorker *worker = caller->worker;
        end_lookups_locked(worker);
        caller->waiting = entries;
        caller->nwait = n;
        for (R_xlen_t i = 0; i < n; ++i) {
            RTTask *target = tasks[i];
            RTWait *w = &entries[i];
            w->caller = caller;
            w->previous = &target->waiters;
            w->next = target->waiters;
            if (w->next) w->next->previous = &w->next;
            target->waiters = w;
            /* A hint for the next dispatch only. A peer can still take
               this job while the caller returns to the worker loop. */
            if (!worker->preferred && target->state == RT_QUEUED && !target->blocked)
                worker->preferred = target;
        }
        pthread_mutex_unlock(&pool_mutex);
        R_live_suspend();
        pthread_mutex_lock(&pool_mutex);
        first = first_completed(tasks, n);
    }
    pthread_mutex_unlock(&pool_mutex);
    checkpoint(job);
    if (first < 0)
        error("cannot wait for unresolved futures with exclusive access or on the session");
    return first;
}

static R_xlen_t wait_for_any(RTTask **tasks, R_xlen_t n)
{
    if (R_live) return worker_wait(R_live->job, tasks, n);
    for (;;) {
        pthread_mutex_lock(&pool_mutex);
        R_xlen_t found = first_completed(tasks, n);
        if (found >= 0) {
            pthread_mutex_unlock(&pool_mutex);
            reap_main();
            return found;
        }
        if (argument_requests && service_argument_locked(NULL)) {
            pthread_mutex_unlock(&pool_mutex);
            continue;
        }
        /* The caller may be forcing an argument of the map at the
           head of the queue. Run a directly requested job before
           admitting more inputs that could all need that argument. */
        if (ready.head && ready.head->map) {
            for (R_xlen_t i = 0; i < n; ++i) {
                RTTask *task = tasks[i];
                if (task->state != RT_QUEUED || task->blocked) continue;
                prefer_locked(task);
                dispatch_locked();
                break;
            }
        }
        wait_for_progress(false);
    }
}

SEXP attribute_hidden do_thread_wait(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    SEXP future = PROTECT(CAR(args));
    RTTask *task = get_future(future);
    wait_for_any(&task, 1);
    SEXP value = read_result(call, task);
    UNPROTECT(1);
    return value;
}

SEXP attribute_hidden do_thread_wait_any(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    SEXP futures = CAR(args);
    if (TYPEOF(futures) != VECSXP) error("'futures' must be a list");
    R_xlen_t n = XLENGTH(futures);
    if (!n) return R_NilValue;
    check_future_process();
    /* An ALTREP element may be transient and a host callback can
       replace a list element during the wait. Root the original handles. */
    SEXP held = PROTECT(allocVector(VECSXP, n));
    RTTask **tasks = (RTTask **) R_alloc(n, sizeof(*tasks));
    for (R_xlen_t i = 0; i < n; ++i) {
        SEXP future = VECTOR_ELT(futures, i);
        SET_VECTOR_ELT(held, i, future);
        tasks[i] = future_task(future);
    }
    R_xlen_t found = wait_for_any(tasks, n);
    UNPROTECT(1);
    return ScalarReal((double) found + 1);
}

typedef struct {
    SEXP call, env, x;
    R_xlen_t length;
    int width;
    RTMap *map;
} RTMapCall;

/* Forward the original dots without matching their names against
   the loop helper's internal arguments. */
static SEXP run_map(void *data)
{
    RTMapCall *caller = data;
    SEXP x = caller->x, env = caller->env;
    if (!isVector(x)) error("invalid native thread map");
    if (R_live_writer)
        error("cannot share values during an in-place replacement");
    SEXP call = PROTECT(R_live_map_call(caller->call, env, x));
    SEXP labels = PROTECT(getAttrib(x, R_NamesSymbol));
    initialize_pool(caller->width);
    R_live_service();
    R_xlen_t n = caller->length;
    SEXP result = PROTECT(allocVector(VECSXP, n));
    SEXP dots = PROTECT(R_findVarInFrame(env, R_DotsSymbol));
    /* An unwinding caller can leave cancelled runners holding the dots
       after the call frame would otherwise clear its arguments. */
    if (TYPEOF(dots) == DOTSXP) MARK_NOT_MUTABLE(dots);
    SEXP policy = PROTECT(R_live_native_policy());
    RLiveSeed seed = R_live_reserve_rng();
    RTMap *map = calloc(1, sizeof(*map));
    if (!map) error("cannot allocate thread map");
    caller->map = map;
    atomic_init(&map->cursor.next, 0);
    map->refs = 1;
    map->length = n;
    map->entry.map = map;
    RLiveJob *job = &map->entry.job;
    init_call(job, call, policy, seed);
    job->dots = dots;
    job->map = &map->cursor;
    R_live_map_start(&map->cursor, result);

    map->previous = &all_maps;
    map->next = all_maps;
    if (all_maps) all_maps->previous = &map->next;
    all_maps = map;
    ++R_live_jobs;
    if (R_thread_native_parent && !pause_depth) R_live_pause(LIVE_PAUSE_NATIVE);
    pthread_mutex_lock(&pool_mutex);
    if (TYPEOF(dots) == DOTSXP) open_arguments_locked(&map->arguments, dots);
    queue_map_locked(map);
    while (map->queued || map->runners || map->failed) {
        if (map->failed) {
            pthread_mutex_unlock(&pool_mutex);
            if (map->entry.limit) R_live_signal_limit(map->entry.limit);
            error("cannot allocate map runner");
        }
        if (argument_requests && service_argument_locked(map)) continue;
        RTTask *task = map->results.head;
        if (!task) {
            wait_for_progress(true);
            pthread_mutex_lock(&pool_mutex);
            continue;
        }
        dequeue_locked(&map->results, task);
        pthread_mutex_unlock(&pool_mutex);
        read_result(caller->call, task);

        pthread_mutex_lock(&pool_mutex);
        if (task->job.has_warnings) --map->stopped;
        unlink_runner_locked(task);
        drop_handle_locked(task);
        queue_map_locked(map);
    }
    pthread_mutex_unlock(&pool_mutex);
    R_live_map_finish(&map->cursor);
    if (labels != R_NilValue) setAttrib(result, R_NamesSymbol, labels);
    UNPROTECT(5);
    return result;
}

/* Close admission before releasing the caller. On unwind the jobs
   retain their shared arguments and cursor until their last use. */
static void release_map(void *data)
{
    RTMap *map = ((RTMapCall *) data)->map;
    if (!map) return;
    pthread_mutex_lock(&pool_mutex);
    close_map_locked(map);
    bool abandoned = map->runners != NULL;
    for (RTTask *task = map->runners; task; task = task->next_sibling)
        drop_handle_locked(task);
    map->runners = NULL;
    if (map->arguments.dots) close_arguments_locked(&map->arguments);
    drop_map_locked(map);
    if (abandoned) notify_main_locked();
    pthread_mutex_unlock(&pool_mutex);
}

attribute_hidden SEXP R_thread_map(SEXP call, SEXP env, SEXP x, R_xlen_t n, int width)
{
    RTMapCall map = { .call = call, .env = env, .x = x, .length = n, .width = width };
    SEXP result = PROTECT(R_ExecWithCleanup(run_map, &map, release_map, &map));
    R_live_service();
    UNPROTECT(1);
    return result;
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
    if (pool_inherited) {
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
        initialize_pool(R_thread_width());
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
    if (pool_inherited)
        error("a native thread pool cannot be reused after fork");
    if (PRIMVAL(op) == 0) {
        if (CAR(args) != R_NilValue)
            return ScalarInteger(future_descriptor(CAR(args)));
        initialize_pool(R_thread_width());
        return ScalarInteger(notification_pipe[0]);
    }
    if (PRIMVAL(op) == 1) {
        drain_notifications(NULL);
        return R_NilValue;
    }
    if (CAR(args) != R_NilValue) {
        RTTask *task = get_future(CAR(args));
        const char *labels[] = {"worker", "lookups", "collections", "bytecode", "native_calls",
                               "requests", "first_request_seconds", "request_seconds",
                               "collection_seconds", "peak_heap_bytes", "waiting",
                               "session_requests", "exclusive", "promoted", "host_calls",
                               "timed_requests"};
        int n = (int) (sizeof(labels) / sizeof(*labels));
        SEXP result = PROTECT(allocVector(REALSXP, n));
        SEXP names = PROTECT(allocVector(STRSXP, n));
        for (int i = 0; i < n; ++i) SET_STRING_ELT(names, i, mkChar(labels[i]));
        pthread_mutex_lock(&pool_mutex);
        RLiveJob *job = &task->job;
        int done = terminal(task->state);
        REAL(result)[0] = task->worker ? task->worker->index + 1 : NA_REAL;
        REAL(result)[1] = (double)job->lookups;
        REAL(result)[2] = done ? (double)job->collections : NA_REAL;
        REAL(result)[3] = done ? (double)job->bytecode : NA_REAL;
        REAL(result)[4] = (double)job->native_calls;
        REAL(result)[5] = done ? (double)job->requests : NA_REAL;
        REAL(result)[6] = done && job->timed_requests ? job->first_request_seconds : NA_REAL;
        REAL(result)[7] = done ? job->request_seconds : NA_REAL;
        REAL(result)[8] = done ? job->collection_seconds : NA_REAL;
        REAL(result)[9] = done ? (double)job->peak_heap_bytes : NA_REAL;
        REAL(result)[10] = task->waiting != NULL;
        REAL(result)[11] = done ? (double)job->session_requests : NA_REAL;
        REAL(result)[12] = job->promoted || job->host_calls;
        REAL(result)[13] = job->promoted;
        REAL(result)[14] = (double)job->host_calls;
        REAL(result)[15] = done ? (double)job->timed_requests : NA_REAL;
        pthread_mutex_unlock(&pool_mutex);
        setAttrib(result, R_NamesSymbol, names);
        UNPROTECT(2);
        return result;
    }
    const char *labels[] = {"backend", "workers", "pending", "max_workers",
                           "experimental", "live_tasks", "young_collections", "joint_collections", "park_seconds",
                           "gc_pause_seconds", "native_pause_seconds",
                           "requests", "session_requests", "table_updates", "exclusive_jobs",
                           "promoted_jobs", "host_calls", "worker_pages", "worker_collections",
                           "worker_vector_reuses", "gc_wait_seconds"};
    int n = (int) (sizeof(labels) / sizeof(*labels));
    SEXP result = PROTECT(allocVector(VECSXP, n));
    SEXP names = PROTECT(allocVector(STRSXP, n));
    for (int i = 0; i < n; ++i) SET_STRING_ELT(names, i, mkChar(labels[i]));
    setAttrib(result, R_NamesSymbol, names);
    SET_VECTOR_ELT(result, 0, mkString("linux-glibc"));
    SET_VECTOR_ELT(result, 1, ScalarInteger(worker_count));
    pthread_mutex_lock(&pool_mutex);
    int tasks = live_tasks;
    pthread_mutex_unlock(&pool_mutex);
    SET_VECTOR_ELT(result, 2, ScalarInteger(R_live_jobs));
    SET_VECTOR_ELT(result, 3, ScalarInteger(RT_MAX_WORKERS));
    SET_VECTOR_ELT(result, 4, ScalarLogical(TRUE));
    SET_VECTOR_ELT(result, 5, ScalarInteger(tasks));
    SET_VECTOR_ELT(result, 6, ScalarReal((double)young_collections));
    SET_VECTOR_ELT(result, 7, ScalarReal((double)joint_collections));
    SET_VECTOR_ELT(result, 8, ScalarReal(park_seconds));
    SET_VECTOR_ELT(result, 9, ScalarReal(gc_pause_seconds));
    SET_VECTOR_ELT(result, 10, ScalarReal(native_pause_seconds));
    SET_VECTOR_ELT(result, 11, ScalarReal((double)completed_requests));
    SET_VECTOR_ELT(result, 12, ScalarReal((double)completed_session_requests));
    SET_VECTOR_ELT(result, 13, ScalarReal((double)table_updates));
    SET_VECTOR_ELT(result, 14, ScalarReal((double)exclusive_jobs));
    SET_VECTOR_ELT(result, 15, ScalarReal((double)promoted_jobs));
    SET_VECTOR_ELT(result, 16, ScalarReal((double)host_calls));
    SET_VECTOR_ELT(result, 17, ScalarReal((double)worker_pages));
    SET_VECTOR_ELT(result, 18, ScalarReal((double)worker_collections));
    SET_VECTOR_ELT(result, 19, ScalarReal((double)worker_vector_reuses));
    SET_VECTOR_ELT(result, 20, ScalarReal(gc_wait_seconds));
    UNPROTECT(2);
    return result;
}

#else
/* The serial interpreter remains buildable on unsupported platforms. */
attribute_hidden void R_thread_select_wait(int entering) {}
attribute_hidden SEXP R_thread_map(SEXP call, SEXP env, SEXP x, R_xlen_t n, int width)
{
    error("native thread backend requires Linux with glibc and pthreads");
}
#define UNAVAILABLE(name) \
SEXP attribute_hidden name(SEXP call, SEXP op, SEXP args, SEXP rho) \
{ error("native thread backend requires Linux with glibc and pthreads"); }
UNAVAILABLE(do_thread_background)
UNAVAILABLE(do_thread_then)
UNAVAILABLE(do_thread_wait)
UNAVAILABLE(do_thread_status)
UNAVAILABLE(do_thread_cancel)
UNAVAILABLE(do_thread_wait_any)
UNAVAILABLE(do_thread_info)
UNAVAILABLE(do_thread_events)
#endif
