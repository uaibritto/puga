#include <sys/resource.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
// Biblioteca de medição (só nos pacotes de teste da P9): registra setrlimit(RLIMIT_NOFILE) e,
// com ORKA_PIN_NOFILE=1, impede elevações que não sejam a do próprio app (ORKA_PIN_ALLOW):
// o `Process` do Foundation, que as baterias usam e o Puga não, elevaria o limite sozinho.
static rlim_t pinned = 0;
static int my_setrlimit(int res, const struct rlimit *rl) {
    if (res == RLIMIT_NOFILE) {
        struct rlimit cur; getrlimit(RLIMIT_NOFILE, &cur);
        fprintf(stderr, "PINO setrlimit NOFILE pedido %llu (atual %llu)\n", (unsigned long long)rl->rlim_cur, (unsigned long long)cur.rlim_cur);
        const char *pin = getenv("ORKA_PIN_NOFILE");
        if (pin && strcmp(pin, "1") == 0) {
            // Só a elevação do próprio app (pedido exatamente igual a ORKA_PIN_ALLOW) passa; a do
            // Foundation (outro valor) é mantida no limite atual.
            const char *allow = getenv("ORKA_PIN_ALLOW");
            int app = allow && rl->rlim_cur == (rlim_t)strtoull(allow, 0, 10);
            if (!app && rl->rlim_cur > cur.rlim_cur) { struct rlimit c = *rl; c.rlim_cur = cur.rlim_cur; fprintf(stderr, "PINO mantido em %llu\n", (unsigned long long)cur.rlim_cur); return setrlimit(res, &c); }
        }
    }
    return setrlimit(res, rl);
}
__attribute__((used)) static struct { const void *n; const void *o; } interpose[] __attribute__((section("__DATA,__interpose"))) = { { (const void *)my_setrlimit, (const void *)setrlimit } };
