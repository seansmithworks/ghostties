#import <Foundation/Foundation.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static atomic_bool sStop;

static void *churn(void *unused) {
    while (!atomic_load(&sStop)) CFRelease(CFBridgingRetain([NSObject new]));
    return NULL;
}

/// Takes the children that have finished off the list. Returns how many are left.
static int reap(pid_t *children, int running) {
    for (int i = running - 1; i >= 0; i--) {
        if (waitpid(children[i], NULL, WNOHANG) != 0) children[i] = children[--running];
    }
    return running;
}

/// Forks `forks` times while `threads` threads create and release objects.
/// Each child releases one object, as starting a terminal's program does, and
/// exits. Returns how many children got stuck (none finishing for 5 seconds),
/// or -1 if the forks could not be made. The stuck ones are ended.
int GhosttiesStuckForks(int forks, int threads) {
    atomic_store(&sStop, false);
    pthread_t workers[threads];
    for (int i = 0; i < threads; i++) {
        if (pthread_create(&workers[i], NULL, churn, NULL) != 0) abort();
    }
    CFTypeRef made = CFBridgingRetain([NSObject new]);
    pid_t children[forks];
    int running = 0;
    BOOL failed = NO;
    for (int i = 0; i < forks && !failed; i++) {
        pid_t child = fork();
        if (child == 0) {
            CFRelease(made);
            _exit(0);
        }
        failed = child < 0;
        if (!failed) children[running++] = child;
        running = reap(children, running);
    }
    atomic_store(&sStop, true);
    for (int i = 0; i < threads; i++) pthread_join(workers[i], NULL);
    CFRelease(made);

    uint64_t progress = clock_gettime_nsec_np(CLOCK_MONOTONIC);
    while (running > 0 && clock_gettime_nsec_np(CLOCK_MONOTONIC) - progress < 5 * NSEC_PER_SEC) {
        int left = reap(children, running);
        if (left < running) progress = clock_gettime_nsec_np(CLOCK_MONOTONIC);
        running = left;
        usleep(10000);
    }
    for (int i = 0; i < running; i++) {
        kill(children[i], SIGKILL);
        waitpid(children[i], NULL, 0);
    }
    return failed ? -1 : running;
}
