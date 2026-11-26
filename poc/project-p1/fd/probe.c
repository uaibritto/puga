// Bloco 8, P1: sonda de descritores embutida numa cópia do Puga.app (código descartável).
//
// Ligada só ao pacote de medição (target/p1/fd/Puga.app), nunca ao app de produção.
// Roda antes do main do app (construtor) e, sem tocar no código do app:
//   1. registra os limites RLIMIT_NOFILE que o processo recebeu de quem o lançou;
//   2. amostra, numa thread própria, quantos descritores estão abertos (máximo e atual);
//   3. executa comandos escritos num arquivo de controle, para medir dentro do processo
//      real: listagens simultâneas, descritores O_EVTONLY até EMFILE e elevação do limite.
//
// Saída e controle ficam na pasta PROBE_DIR (definida na compilação, dentro de target/).
// Nada é enviado para fora da máquina; nada do conteúdo dos arquivos é lido.

#include <CoreServices/CoreServices.h>
#include <dirent.h>
#include <dispatch/dispatch.h>
#include <errno.h>
#include <fcntl.h>
#include <libgen.h>
#include <libproc.h>
#include <stdarg.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

#ifndef PROBE_DIR
#error "defina PROBE_DIR"
#endif

static atomic_int g_max = 0;
static atomic_int g_max_fd_number = 0;
static _Atomic double g_fast_until = 0;
static FILE *g_log;
static struct timespec g_t0;

static double now_ms(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (t.tv_sec - g_t0.tv_sec) * 1e3 + (t.tv_nsec - g_t0.tv_nsec) / 1e6;
}

// Conta os descritores abertos do próprio processo e o maior número de descritor.
static int count_fds(int *highest) {
    static struct proc_fdinfo buf[16384];
    int bytes = proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, buf, sizeof buf);
    if (bytes <= 0) return -1;
    int n = bytes / (int)PROC_PIDLISTFD_SIZE;
    int hi = -1;
    for (int i = 0; i < n; i++) if (buf[i].proc_fd > hi) hi = buf[i].proc_fd;
    if (highest) *highest = hi;
    return n;
}

static void logf_(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
static void logf_(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    fprintf(g_log, "%.1f ", now_ms());
    vfprintf(g_log, fmt, ap);
    fputc('\n', g_log);
    fflush(g_log);
    va_end(ap);
}

static void log_limits(const char *label) {
    struct rlimit rl;
    getrlimit(RLIMIT_NOFILE, &rl);
    char hard[32];
    if (rl.rlim_max == RLIM_INFINITY) snprintf(hard, sizeof hard, "ilimitado");
    else snprintf(hard, sizeof hard, "%llu", (unsigned long long)rl.rlim_max);
    logf_("limites %s: flexivel=%llu rigido=%s", label, (unsigned long long)rl.rlim_cur, hard);
}

// --- comandos -----------------------------------------------------------------------

// Listagem no estilo da T1: openat relativo à pai, fdopendir, readdir. Vários ao mesmo
// tempo, cada um numa thread, para ver quantos descritores uma listagem ocupa.
static const char *g_list_dir;
static atomic_int g_list_ready;
static void *list_worker(void *arg) {
    (void)arg;
    char a[1024], b[1024];
    strlcpy(a, g_list_dir, sizeof a);
    strlcpy(b, g_list_dir, sizeof b);
    int parent = open(dirname(a), O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (parent < 0) { atomic_fetch_add(&g_list_ready, 1); return NULL; }
    int fd = openat(parent, basename(b), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    DIR *d = fd >= 0 ? fdopendir(fd) : NULL;
    long n = 0;
    atomic_fetch_add(&g_list_ready, 1);
    if (d) {
        struct dirent *e;
        while ((e = readdir(d))) { n++; if ((n & 1023) == 0) usleep(200); }
        closedir(d);
    }
    close(parent);
    return (void *)n;
}

static void cmd_list(int threads, const char *dir) {
    g_list_dir = dir;
    atomic_store(&g_list_ready, 0);
    int hi = 0, before = count_fds(&hi);
    pthread_t t[64];
    if (threads > 64) threads = 64;
    for (int i = 0; i < threads; i++) pthread_create(&t[i], NULL, list_worker, NULL);
    while (atomic_load(&g_list_ready) < threads) usleep(100);
    int during = count_fds(&hi);
    for (int i = 0; i < threads; i++) pthread_join(t[i], NULL);
    int after = count_fds(&hi);
    logf_("listagens simultaneas=%d antes=%d durante=%d depois=%d (por listagem: %.1f)",
          threads, before, during, after, (double)(during - before) / threads);
}

// Abre O_EVTONLY numa pasta até o sistema recusar: mostra quantos observadores cabem no
// processo real, com o que o app já tem aberto. Depois fecha tudo.
static void cmd_evtonly(const char *dir) {
    static int fds[20000];
    int n = 0, err = 0, hi = 0;
    int before = count_fds(&hi);
    while (n < 20000) {
        int fd = open(dir, O_EVTONLY | O_CLOEXEC);
        if (fd < 0) { err = errno; break; }
        fds[n++] = fd;
    }
    int at_full = count_fds(&hi);
    int hi_full = hi;
    // Com tudo cheio, o app ainda consegue abrir um arquivo? (o que a reserva protege)
    int probe = open(PROBE_DIR "/reserva-teste", O_RDWR | O_CREAT | O_CLOEXEC, 0600);
    int probe_errno = probe < 0 ? errno : 0;
    if (probe >= 0) close(probe);
    for (int i = 0; i < n; i++) close(fds[i]);
    int after = count_fds(&hi);
    logf_("evtonly abertos=%d erro=%s em_uso_antes=%d cheio=%d maior_fd=%d depois=%d abrir_arquivo_cheio=%s",
          n, err ? strerror(err) : "nenhum", before, at_full, hi_full, after,
          probe_errno ? strerror(probe_errno) : "ok");
}

// Tenta elevar o limite flexível a um valor e registra o que o sistema aceita.
static void cmd_raise(long long want) {
    struct rlimit rl;
    getrlimit(RLIMIT_NOFILE, &rl);
    rlim_t old = rl.rlim_cur;
    rl.rlim_cur = (rlim_t)want;
    int r = setrlimit(RLIMIT_NOFILE, &rl);
    int e = r ? errno : 0;
    struct rlimit got;
    getrlimit(RLIMIT_NOFILE, &got);
    logf_("elevar para %lld: %s, flexivel agora=%llu (antes %llu)", want, r ? strerror(e) : "aceito",
          (unsigned long long)got.rlim_cur, (unsigned long long)old);
}

// Um fluxo FSEvents na raiz, como a T3 prevê nos projetos comuns: quantos descritores ocupa?
static void fse_cb(ConstFSEventStreamRef s, void *info, size_t n, void *paths,
                   const FSEventStreamEventFlags flags[], const FSEventStreamEventId ids[]) {
    (void)s; (void)info; (void)n; (void)paths; (void)flags; (void)ids;
}
static void cmd_fsevents(const char *dir) {
    int hi = 0, before = count_fds(&hi);
    CFStringRef path = CFStringCreateWithCString(NULL, dir, kCFStringEncodingUTF8);
    CFArrayRef paths = CFArrayCreate(NULL, (const void **)&path, 1, &kCFTypeArrayCallBacks);
    FSEventStreamRef st = FSEventStreamCreate(NULL, fse_cb, NULL, paths, kFSEventStreamEventIdSinceNow, 0.05,
        kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot);
    dispatch_queue_t q = dispatch_queue_create("p1.fse", NULL);
    FSEventStreamSetDispatchQueue(st, q);
    int started = FSEventStreamStart(st);
    usleep(300000);
    int during = count_fds(&hi);
    FSEventStreamStop(st); FSEventStreamInvalidate(st); FSEventStreamRelease(st);
    CFRelease(paths); CFRelease(path);
    usleep(100000);
    int after = count_fds(&hi);
    logf_("fsevents iniciado=%d antes=%d durante=%d depois=%d", started, before, during, after);
}

// Mantém N descritores O_EVTONLY abertos (para levar os números acima de FD_SETSIZE e
// ver se o app continua funcionando), até "soltar".
static int g_held[20000];
static int g_nheld = 0;
static void cmd_hold(int n, const char *dir) {
    int err = 0;
    while (g_nheld < n && g_nheld < 20000) {
        int fd = open(dir, O_EVTONLY | O_CLOEXEC);
        if (fd < 0) { err = errno; break; }
        g_held[g_nheld++] = fd;
    }
    int hi = 0, c = count_fds(&hi);
    logf_("segurando=%d erro=%s em_uso=%d maior_fd=%d", g_nheld, err ? strerror(err) : "nenhum", c, hi);
}
static void cmd_release(void) {
    for (int i = 0; i < g_nheld; i++) close(g_held[i]);
    g_nheld = 0;
    int hi = 0, c = count_fds(&hi);
    logf_("soltos; em_uso=%d", c);
}

static void run_command(char *line) {
    char *nl = strchr(line, '\n');
    if (nl) *nl = 0;
    char arg[1024] = {0};
    int k = 0;
    long long v = 0;
    if (strcmp(line, "contar") == 0) {
        int hi = 0, n = count_fds(&hi);
        logf_("contagem atual=%d maxima=%d maior_fd=%d", n, atomic_load(&g_max), hi);
    } else if (strcmp(line, "zerar") == 0) {
        atomic_store(&g_max, count_fds(NULL));
        logf_("maximo zerado");
    } else if (sscanf(line, "listar %d %1023[^\n]", &k, arg) == 2) {
        cmd_list(k, arg);
    } else if (sscanf(line, "evtonly %1023[^\n]", arg) == 1) {
        cmd_evtonly(arg);
    } else if (sscanf(line, "elevar %lld", &v) == 1) {
        cmd_raise(v);
    } else if (sscanf(line, "rapido %lld", &v) == 1) {
        atomic_store(&g_max, count_fds(NULL));
        atomic_store(&g_fast_until, now_ms() + (double)v * 1000.0);
        logf_("amostragem sem pausa por %lld s (maximo zerado)", v);
    } else if (sscanf(line, "fsevents %1023[^\n]", arg) == 1) {
        cmd_fsevents(arg);
    } else if (sscanf(line, "segurar %d %1023[^\n]", &k, arg) == 2) {
        cmd_hold(k, arg);
    } else if (strcmp(line, "soltar") == 0) {
        cmd_release();
    } else if (strcmp(line, "limites") == 0) {
        log_limits("agora");
    } else {
        logf_("comando desconhecido: %s", line);
    }
    logf_("ok");
}

static void *sampler(void *arg) {
    (void)arg;
    const char *cmdpath = PROBE_DIR "/comando";
    unsigned tick = 0;
    for (;;) {
        int hi = 0, n = count_fds(&hi);
        int m = atomic_load(&g_max);
        while (n > m && !atomic_compare_exchange_weak(&g_max, &m, n)) {}
        int h = atomic_load(&g_max_fd_number);
        while (hi > h && !atomic_compare_exchange_weak(&g_max_fd_number, &h, hi)) {}
        if (++tick % (now_ms() < atomic_load(&g_fast_until) ? 20000 : 50) == 0) { // a cada ~100 ms, verifica se há comando
            FILE *f = fopen(cmdpath, "r");
            if (f) {
                char line[1200];
                if (fgets(line, sizeof line, f)) { fclose(f); unlink(cmdpath); run_command(line); }
                else { fclose(f); unlink(cmdpath); }
            }
        }
        if (now_ms() >= atomic_load(&g_fast_until)) usleep(2000);
    }
    return NULL;
}

__attribute__((constructor)) static void probe_start(void) {
    clock_gettime(CLOCK_MONOTONIC, &g_t0);
    g_log = fopen(PROBE_DIR "/sonda.log", "a");
    if (!g_log) return;
    char exe[PROC_PIDPATHINFO_MAXSIZE] = {0};
    proc_pidpath(getpid(), exe, sizeof exe);
    logf_("inicio pid=%d ppid=%d exe=%s", getpid(), getppid(), exe);
    log_limits("ao iniciar");
    int hi = 0, n = count_fds(&hi);
    atomic_store(&g_max, n);
    logf_("descritores no construtor=%d maior_fd=%d", n, hi);
    pthread_t t;
    pthread_create(&t, NULL, sampler, NULL);
    pthread_detach(t);
}
