// info [0|1]: the zones, with or without the stand-in, in the parent and in the
// child of a fork. Then one step at a time in children of their own.
// info 0|1 <framework>: the same steps after CEF is loaded.
#include "EarlyMallocZone.h"
#include <dlfcn.h>
#include <mach/mach.h>
#include <malloc/malloc.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>
static malloc_zone_t *zones[16];
static unsigned count;
static void list(const char *who) {
    for (unsigned i = 0; i < count; i++) {
        char text[256];
        malloc_zone_t *z = zones[i];
        int n = snprintf(text, sizeof text, "  %s zone %u v%u try_free_default %p %s\n", who, i, z->version,
                         z->version >= 13 ? (void *)z->try_free_default : NULL, z->zone_name ? z->zone_name : "?");
        write(1, text, (size_t)n);
    }
}
int main(int argc, char **argv) {
    if (atoi(argv[1])) GhosttiesInstallEarlyMallocZone();
    if (argc > 2 && !dlopen(argv[2], RTLD_LAZY | RTLD_LOCAL | RTLD_FIRST)) return puts(dlerror());
    vm_address_t *all;
    unsigned n;
    malloc_get_all_zones(mach_task_self(), NULL, &all, &n);
    for (count = 0; count < n && count < 16; count++) zones[count] = (malloc_zone_t *)all[count];
    list("parent");
    const char *steps[] = {"nothing", "malloc", "calloc", "realloc of the parent's", "free of the parent's", "malloc, free", "free of a large one"};
    char *small = malloc(32), *large = malloc(100000);
    fflush(stdout);
    for (int step = 0; step < 7; step++) {
        pid_t pid = fork();
        if (pid == 0) {
            alarm(10);
            void *volatile p = NULL;
            if (step == 0) list("child ");
            if (step == 1) p = malloc(32);
            if (step == 2) p = calloc(1, 32);
            if (step == 3) p = realloc(small, 5000);
            if (step == 4) free(small);
            if (step == 5) { p = malloc(32); free(p); }
            if (step == 6) free(large);
            _exit(0);
        }
        int status = 0;
        waitpid(pid, &status, 0);
        printf("  child, %s: status %d\n", steps[step], status);
        fflush(stdout);
    }
    return 0;
}
