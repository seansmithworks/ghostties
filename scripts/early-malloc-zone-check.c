// Checks macos/Sources/Helpers/CEF/EarlyMallocZone.c without the app: that it
// gets in front, that memory and `fork` work through it, and that the real CEF
// then loads into a busy process without taking the system's allocator away.
//
//   clang -O2 -fno-builtin -Wall -Werror -arch arm64 -mmacosx-version-min=13.0 \
//     -I macos/Sources/Helpers/CEF macos/Sources/Helpers/CEF/EarlyMallocZone.c \
//     scripts/early-malloc-zone-check.c -o /tmp/early-malloc-zone-check
//   /tmp/early-malloc-zone-check "vendor/cef/Release/Chromium Embedded Framework.framework"
//
// Each case runs in a process of its own, as CEF can only be loaded once.
#include "EarlyMallocZone.h"
#include <dlfcn.h>
#include <mach/mach.h>
#include <malloc/malloc.h>
#include <pthread.h>
#include <signal.h>
#include <spawn.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

#define CHECK(ok, ...)                 \
    do {                               \
        if (!(ok)) {                   \
            fprintf(stderr, "  ");     \
            fprintf(stderr, __VA_ARGS__); \
            fprintf(stderr, "\n");     \
            _exit(1);                  \
        }                              \
    } while (0)

static const char *standIn = "DelegatingDefaultZoneForPartitionAlloc";

// Where the named zone is in the list, or -1. `names` gets the whole list.
static int zoneIndex(const char *name, char *names, size_t size) {
    vm_address_t *zones = NULL;
    unsigned count = 0;
    malloc_get_all_zones(mach_task_self(), NULL, &zones, &count);
    int found = -1;
    if (names) names[0] = 0;
    for (unsigned i = 0; i < count; i++) {
        const char *zone = malloc_get_zone_name((malloc_zone_t *)zones[i]);
        if (!zone) zone = "?";
        if (found < 0 && strcmp(zone, name) == 0) found = (int)i;
        if (names) {
            strlcat(names, " ", size);
            strlcat(names, zone, size);
        }
    }
    return found;
}

static atomic_bool busy = true;
static atomic_ulong rounds;

static void *allocate(void *seed) {
    char *blocks[64] = {0};
    unsigned random = (unsigned)(uintptr_t)seed;
    while (busy) {
        unsigned i = (random = random * 1103515245 + 12345) >> 16 & 63;
        size_t size = 16 + (random >> 8 & 2047);
        if (random & 0x40000) {
            blocks[i] = realloc(blocks[i], size);
        } else {
            free(blocks[i]);
            blocks[i] = calloc(1, size);
        }
        CHECK(blocks[i] && malloc_size(blocks[i]) >= size, "a block of %zu came back too small", size);
        blocks[i][size - 1] = 1;
        rounds++;
    }
    for (int i = 0; i < 64; i++) free(blocks[i]);
    return NULL;
}

static pthread_t threads[8];
static void startThreads(void) {
    for (long i = 0; i < 8; i++) pthread_create(&threads[i], NULL, allocate, (void *)(i * 7919 + 1));
    while (rounds < 10000) usleep(100);
}
static void stopThreads(void) {
    busy = false;
    for (int i = 0; i < 8; i++) pthread_join(threads[i], NULL);
}

static void install(void) {
    char names[512];
    GhosttiesInstallEarlyMallocZone();
    CHECK(zoneIndex(standIn, names, sizeof names) == 0, "the stand-in is not first:%s", names);
}

static void caseAllocate(void) {
    char *before = strdup("made before the stand-in");
    install();
    before = realloc(before, 5000);
    CHECK(strcmp(before, "made before the stand-in") == 0, "realloc lost what was in a block");
    free(before);
    startThreads();
    void *block = NULL;
    for (int i = 0; i < 1000; i++) {
        CHECK(posix_memalign(&block, 4096, 10000) == 0 && (uintptr_t)block % 4096 == 0, "posix_memalign");
        free(block);
        block = aligned_alloc(64, 640);
        CHECK(block && (uintptr_t)block % 64 == 0, "aligned_alloc");
        free(block);
        free(valloc(9000));
        free(reallocf(malloc(9), 99));
        malloc_zone_t *zone = malloc_default_zone();
        void *batch[32];
        unsigned got = malloc_zone_batch_malloc(zone, 64, batch, 32);
        malloc_zone_batch_free(zone, batch, got);
        block = malloc_zone_realloc(zone, malloc_zone_malloc(zone, 77), 777);
        CHECK(block && malloc_zone_from_ptr(block), "nobody owns a block");
        malloc_zone_free(zone, block);
    }
    stopThreads();
    malloc_statistics_t stats = {0};
    malloc_zone_statistics(NULL, &stats);
    CHECK(stats.size_in_use > 0, "the statistics are empty");
    CHECK(malloc_zone_check(NULL), "malloc_zone_check");
    malloc_zone_pressure_relief(NULL, 0);
}

// What the child of a fork does. Opening a terminal forks and then runs a program.
static void childAllocates(void) {
    alarm(10);  // A lock left held by a thread that is not here would hang it.
    free(malloc(16));
    void *block = realloc(malloc(100), 5000);
    free(block);
    _exit(block ? 0 : 1);
}
static void childRunsProgram(void) {
    alarm(10);
    free(strdup("the program to run"));
    execl("/usr/bin/true", "true", NULL);
    _exit(1);
}

static void forkMany(int times, void (*child)(void)) {
    for (int i = 0; i < times; i++) {
        pid_t pid = fork();
        if (pid == 0) child();
        int status = 0;
        waitpid(pid, &status, 0);
        CHECK(pid > 0 && status == 0, "fork %d: status %d", i, status);
    }
}

// The same forks without the stand-in: if these fail too, it is not to blame.
static void caseForkControl(void) {
    startThreads();
    forkMany(300, childAllocates);
    stopThreads();
}
static void caseForkQuiet(void) {
    install();
    forkMany(300, childAllocates);
}
static void caseFork(void) {
    install();
    startThreads();
    forkMany(300, childAllocates);
    stopThreads();
}
static void caseForkExec(void) {
    install();
    startThreads();
    forkMany(100, childRunsProgram);
    stopThreads();
}

// On macOS 15 and older the system zone is usually the nano zone, which drops
// its `try_free_default` in the child of a fork. Newer ones rarely use it, so
// this does the same to whatever zone is there.
static void caseForkNano(void) {
    install();
    malloc_zone_t *system = NULL;
    vm_address_t *zones = NULL;
    unsigned count = 0;
    malloc_get_all_zones(mach_task_self(), NULL, &zones, &count);
    for (unsigned i = 0; i < count; i++) {
        malloc_zone_t *zone = (malloc_zone_t *)zones[i];
        if (zone->zone_name && !strcmp(zone->zone_name, "DefaultMallocZone")) system = zone;
    }
    CHECK(system, "no system zone");
    vm_address_t page = trunc_page((vm_address_t)system);
    vm_size_t size = round_page((vm_address_t)system + sizeof *system) - page;
    CHECK(vm_protect(mach_task_self(), page, size, 0, VM_PROT_READ | VM_PROT_WRITE) == KERN_SUCCESS,
          "the system zone can't be changed");
    __typeof__(system->try_free_default) tryFree = system->try_free_default;
    system->try_free_default = NULL;
    pid_t pid = fork();
    if (pid == 0) childAllocates();
    system->try_free_default = tryFree;
    int status = 0;
    waitpid(pid, &status, 0);
    CHECK(pid > 0 && status == 0, "status %d", status);
}

static void caseSpawn(void) {
    install();
    startThreads();
    for (int i = 0; i < 100; i++) {
        pid_t pid;
        int status = 0;
        char *arguments[] = {"true", NULL};
        CHECK(posix_spawn(&pid, "/usr/bin/true", NULL, NULL, arguments, environ) == 0, "posix_spawn %d", i);
        waitpid(pid, &status, 0);
        CHECK(status == 0, "posix_spawn %d: status %d", i, status);
    }
    stopThreads();
}

static void caseLoad(const char *framework) {
    char path[4096], names[512];
    snprintf(path, sizeof path, "%s/Chromium Embedded Framework", framework);
    install();
    startThreads();
    CHECK(dlopen(path, RTLD_LAZY | RTLD_LOCAL | RTLD_FIRST), "%s", dlerror());
    usleep(20000);
    stopThreads();
    // CEF swaps the stand-in for its own zone if it knows the name. If not, it
    // takes the first zone out and puts it back last, and that must not be the
    // system's.
    int chromium = zoneIndex("PartitionAlloc", names, sizeof names);
    int system = zoneIndex("DefaultMallocZone", NULL, 0);
    int purgeable = zoneIndex("DefaultPurgeableMallocZone", NULL, 0);
    CHECK(chromium == 0, "Chromium's zone is not first:%s", names);
    CHECK(zoneIndex(standIn, NULL, 0) < 0, "CEF did not know the stand-in by its name:%s", names);
    CHECK(system > 0 && system < purgeable, "loading CEF took the system's zone out of the list:%s", names);
}

// With other threads running, installing is what would crash.
static void caseLateInstall(void) {
    startThreads();
    GhosttiesInstallEarlyMallocZone();
    usleep(2000);
    stopThreads();
    CHECK(zoneIndex(standIn, NULL, 0) < 0, "installed with other threads running");
}

static void caseTurnedOff(void) {
    setenv("GHOSTTIES_NO_EARLY_MALLOC_ZONE", "1", 1);
    GhosttiesInstallEarlyMallocZone();
    CHECK(zoneIndex(standIn, NULL, 0) < 0, "installed though turned off");
}

static int run(char *self, char *name, char *framework, int times) {
    int failed = 0;
    for (int i = 0; i < times; i++) {
        pid_t child;
        int status = 0;
        char *arguments[] = {self, framework, name, NULL};
        if (posix_spawn(&child, self, NULL, NULL, arguments, environ) != 0) return 1;
        waitpid(child, &status, 0);
        if (WIFSIGNALED(status)) fprintf(stderr, "  crashed: %s\n", strsignal(WTERMSIG(status)));
        failed += status != 0;
    }
    printf("%s %s: %d of %d failed\n", failed ? "FAIL" : "ok  ", name, failed, times);
    fflush(stdout);
    return failed;
}

int main(int count, char **arguments) {
    if (count == 3) {
        const char *name = arguments[2];
        if (!strcmp(name, "allocate")) caseAllocate();
        else if (!strcmp(name, "fork-control")) caseForkControl();
        else if (!strcmp(name, "fork-quiet")) caseForkQuiet();
        else if (!strcmp(name, "fork")) caseFork();
        else if (!strcmp(name, "fork-exec")) caseForkExec();
        else if (!strcmp(name, "fork-nano")) caseForkNano();
        else if (!strcmp(name, "posix-spawn")) caseSpawn();
        else if (!strcmp(name, "load-cef")) caseLoad(arguments[1]);
        else if (!strcmp(name, "late-install")) caseLateInstall();
        else if (!strcmp(name, "turned-off")) caseTurnedOff();
        else _exit(2);
        _exit(0);  // Not `exit`: CEF was loaded, never started.
    }
    if (count != 2) {
        fprintf(stderr, "usage: %s <Chromium Embedded Framework.framework>\n", arguments[0]);
        return 2;
    }
    static const struct { char *name; int times; } cases[] = {
        {"allocate", 3}, {"fork-control", 1}, {"fork-quiet", 1}, {"fork", 1}, {"fork-exec", 1},
        {"fork-nano", 1}, {"posix-spawn", 1}, {"late-install", 20}, {"turned-off", 1}, {"load-cef", 20},
    };
    int failed = 0;
    for (size_t i = 0; i < sizeof cases / sizeof *cases; i++) {
        failed += run(arguments[0], cases[i].name, arguments[1], cases[i].times);
    }
    return failed ? 1 : 0;
}
