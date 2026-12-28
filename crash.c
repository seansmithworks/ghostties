// Prints where a crash happened, then lets it crash so macOS writes its report.
#include <dlfcn.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ucontext.h>
#include <unistd.h>
static void line(const char *what, uintptr_t at) {
    char text[512];
    Dl_info info = {0};
    dladdr((void *)at, &info);
    const char *image = info.dli_fname ? strrchr(info.dli_fname, '/') + 1 : "?";
    int n = snprintf(text, sizeof text, "    %s 0x%lx %s %s+%lu\n", what, (unsigned long)at, image,
                     info.dli_sname ? info.dli_sname : "?", info.dli_saddr ? (unsigned long)(at - (uintptr_t)info.dli_saddr) : 0);
    write(2, text, (size_t)n);
}
static void crashed(int number, siginfo_t *info, void *context) {
    ucontext_t *c = context;
#if defined(__arm64__)
    uintptr_t pc = c->uc_mcontext->__ss.__pc, fp = c->uc_mcontext->__ss.__fp;
    line("address", (uintptr_t)info->si_addr); line("pc     ", pc); line("lr     ", c->uc_mcontext->__ss.__lr);
#else
    uintptr_t pc = c->uc_mcontext->__ss.__rip, fp = c->uc_mcontext->__ss.__rbp;
    line("address", (uintptr_t)info->si_addr); line("pc     ", pc);
    line("return ", *(uintptr_t *)c->uc_mcontext->__ss.__rsp);
#endif
    for (int i = 0; i < 12 && fp && fp % 8 == 0; i++) {
        uintptr_t *frame = (uintptr_t *)fp;
        if (!frame[1]) break;
        line("frame  ", frame[1]);
        if (frame[0] <= fp) break;
        fp = frame[0];
    }
    signal(number, SIG_DFL);
    raise(number);
}
__attribute__((constructor)) static void watch(void) {
    static char stack[65536];
    sigaltstack(&(stack_t){.ss_sp = stack, .ss_size = sizeof stack}, NULL);
    struct sigaction action = {.sa_sigaction = crashed, .sa_flags = SA_SIGINFO | SA_ONSTACK};
    sigaction(SIGSEGV, &action, NULL);
    sigaction(SIGBUS, &action, NULL);
}
