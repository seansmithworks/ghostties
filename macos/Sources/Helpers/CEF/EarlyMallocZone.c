#include "EarlyMallocZone.h"
#include <mach/mach.h>
#include <malloc/malloc.h>
#include <os/log.h>
#include <stddef.h>
#include <stdlib.h>

// The zone every call is passed to. Its own pointer has to be passed too: the
// system reads its private data from there.
static malloc_zone_t *sys;

static void *zoneMalloc(malloc_zone_t *z, size_t size) { return sys->malloc(sys, size); }
static void *zoneCalloc(malloc_zone_t *z, size_t n, size_t size) { return sys->calloc(sys, n, size); }
static void *zoneValloc(malloc_zone_t *z, size_t size) { return sys->valloc(sys, size); }
static void *zoneRealloc(malloc_zone_t *z, void *p, size_t size) { return sys->realloc(sys, p, size); }
static void *zoneMemalign(malloc_zone_t *z, size_t align, size_t size) { return sys->memalign(sys, align, size); }
static unsigned zoneBatchMalloc(malloc_zone_t *z, size_t size, void **out, unsigned n) {
    return sys->batch_malloc(sys, size, out, n);
}
static void *zoneMallocWithOptions(malloc_zone_t *z, size_t align, size_t size, uint64_t options) {
    return sys->malloc_with_options(sys, align, size, options);
}
static void *zoneTypeMalloc(malloc_zone_t *z, size_t size, malloc_type_id_t type) {
    return sys->malloc_type_malloc(sys, size, type);
}
static void *zoneTypeCalloc(malloc_zone_t *z, size_t n, size_t size, malloc_type_id_t type) {
    return sys->malloc_type_calloc(sys, n, size, type);
}
static void *zoneTypeRealloc(malloc_zone_t *z, void *p, size_t size, malloc_type_id_t type) {
    return sys->malloc_type_realloc(sys, p, size, type);
}
static void *zoneTypeMemalign(malloc_zone_t *z, size_t align, size_t size, malloc_type_id_t type) {
    return sys->malloc_type_memalign(sys, align, size, type);
}
static void *zoneTypeMallocWithOptions(malloc_zone_t *z, size_t align, size_t size, uint64_t options,
                                       malloc_type_id_t type) {
    return sys->malloc_type_malloc_with_options(sys, align, size, options, type);
}

static void zoneFree(malloc_zone_t *z, void *p) { sys->free(sys, p); }
static void zoneFreeDefiniteSize(malloc_zone_t *z, void *p, size_t size) { sys->free_definite_size(sys, p, size); }
static void zoneTryFreeDefault(malloc_zone_t *z, void *p) {
    // Not every zone has one, and the nano zone, first on macOS 15, drops its own
    // in the child of a fork. macOS then frees through the owner, so this does.
    void (*tryFree)(malloc_zone_t *, void *) = sys->try_free_default;
    if (tryFree) return tryFree(sys, p);
    malloc_zone_t *owner = malloc_zone_from_ptr(p);
    malloc_zone_free(owner ? owner : sys, p);
}
static void zoneBatchFree(malloc_zone_t *z, void **p, unsigned n) { sys->batch_free(sys, p, n); }

// The system zone is still in the list and answers for its own memory, so this
// one owns nothing, counts nothing and has nothing to lock around a fork.
static size_t zoneSize(malloc_zone_t *z, const void *p) { return 0; }
static boolean_t zoneClaimedAddress(malloc_zone_t *z, void *p) { return 0; }
static size_t zonePressureRelief(malloc_zone_t *z, size_t goal) { return 0; }
static void zoneDestroy(malloc_zone_t *z) {}

static kern_return_t introEnumerator(task_t task, void *context, unsigned mask, vm_address_t zone,
                                     memory_reader_t reader, vm_range_recorder_t recorder) {
    return KERN_SUCCESS;
}
static size_t introGoodSize(malloc_zone_t *z, size_t size) { return sys->introspect->good_size(sys, size); }
static boolean_t introCheck(malloc_zone_t *z) { return 1; }
static void introPrint(malloc_zone_t *z, boolean_t verbose) {}
static void introLog(malloc_zone_t *z, void *address) {}
static void introLock(malloc_zone_t *z) {}
static void introStatistics(malloc_zone_t *z, malloc_statistics_t *stats) {
    *stats = (malloc_statistics_t){0};
}
static boolean_t introNo(malloc_zone_t *z) { return 0; }
static void introDischarge(malloc_zone_t *z, void *p) {}

static unsigned threadCount(void) {
    thread_act_array_t threads = NULL;
    mach_msg_type_number_t count = 0;
    if (task_threads(mach_task_self(), &threads, &count) != KERN_SUCCESS) return 0;
    for (unsigned i = 0; i < count; i++) mach_port_deallocate(mach_task_self(), threads[i]);
    vm_deallocate(mach_task_self(), (vm_address_t)threads, count * sizeof(*threads));
    return count;
}

void GhosttiesInstallEarlyMallocZone(void) {
    const char *off = getenv("GHOSTTIES_NO_EARLY_MALLOC_ZONE");
    if (off && off[0] == '1' && off[1] == '\0') {
        os_log(OS_LOG_DEFAULT, "[EarlyMallocZone] Not installed: turned off in the environment.");
        return;
    }
    unsigned threads = threadCount();
    if (threads != 1) {
        os_log(OS_LOG_DEFAULT, "[EarlyMallocZone] Not installed: %u threads at launch, not 1.", threads);
        return;
    }

    // Not malloc_default_zone(), which does not return the first zone.
    vm_address_t *zones = NULL;
    unsigned count = 0;
    if (malloc_get_all_zones(mach_task_self(), NULL, &zones, &count) != KERN_SUCCESS || count == 0) return;
    sys = (malloc_zone_t *)zones[0];
    if (sys->version < 16) {
        os_log(OS_LOG_DEFAULT, "[EarlyMallocZone] Not installed: the system zone is version %u, not 16.", sys->version);
        return;
    }
    // macOS makes this one on first use. Now, so the order set below stays.
    malloc_zone_t *purgeable = malloc_default_purgeable_zone();

    static malloc_introspection_t introspection = {
        .enumerator = introEnumerator,
        .good_size = introGoodSize,
        .check = introCheck,
        .print = introPrint,
        .log = introLog,
        .force_lock = introLock,
        .force_unlock = introLock,
        .statistics = introStatistics,
        .zone_locked = introNo,
        .enable_discharge_checking = introNo,
        .disable_discharge_checking = introLock,
        .discharge = introDischarge,
        .reinit_lock = introLock,
    };
    static malloc_zone_t zone = {
        .version = 16,  // The newest layout known here, even if the system's is newer.
        .zone_name = "DelegatingDefaultZoneForPartitionAlloc",  // Chromium looks for this name.
        .introspect = &introspection,
        .size = zoneSize,
        .malloc = zoneMalloc,
        .calloc = zoneCalloc,
        .valloc = zoneValloc,
        .free = zoneFree,
        .realloc = zoneRealloc,
        .destroy = zoneDestroy,
        .memalign = zoneMemalign,
        .pressure_relief = zonePressureRelief,
        .claimed_address = zoneClaimedAddress,
        .batch_malloc = zoneBatchMalloc,
        .batch_free = zoneBatchFree,
        .free_definite_size = zoneFreeDefiniteSize,
        .try_free_default = zoneTryFreeDefault,
        .malloc_type_malloc = zoneTypeMalloc,
        .malloc_type_calloc = zoneTypeCalloc,
        .malloc_type_realloc = zoneTypeRealloc,
        .malloc_type_memalign = zoneTypeMemalign,
    };

    // Without these, macOS uses the ones above.
    if (sys->malloc_with_options) zone.malloc_with_options = zoneMallocWithOptions;
    if (sys->malloc_type_malloc_with_options) zone.malloc_type_malloc_with_options = zoneTypeMallocWithOptions;

    // Unregistering moves the last zone into the gap, so this one ends up
    // first, with the system's behind it and the purgeable one last.
    malloc_zone_register(&zone);
    malloc_zone_unregister(sys);
    malloc_zone_register(sys);
    malloc_zone_unregister(purgeable);
    malloc_zone_register(purgeable);
}
