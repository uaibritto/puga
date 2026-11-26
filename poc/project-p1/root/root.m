// Bloco 8, P1: A2 × A3 para acompanhar a raiz do projeto (código descartável).
//
// A2: descritor O_EVTONLY na raiz + kqueue (EVFILT_VNODE) + fcntl(F_GETPATH).
// A3: fsgetpath(fsid, identificador da raiz), sem descritor aberto.
//
// Cada cenário cria uma raiz nova, registra a identidade (UUID do volume, identificador
// da pasta, data de criação: ADR 0005, seção 3.2), arma A2 e A3, faz a ação no disco e
// pergunta às duas onde a raiz está. Um caminho devolvido só conta como correto se a
// identidade nesse caminho for a original (regra 1 da T6: nunca aceitar outra pasta que
// apareceu no caminho antigo). Nada sai da máquina; nenhum conteúdo de arquivo é lido.
//
// Uso: root <rótulo-do-volume> <pasta-base-no-volume> [imagem.dmg]
//      com imagem, também roda "volume ejetado" e "volume remontado" (hdiutil, sem sudo).

#import <Foundation/Foundation.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/attr.h>
#include <sys/event.h>
#include <sys/fsgetpath.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

typedef struct {
    int ok;
    uuid_t vol;
    uint64_t fileid;
    struct timespec crtime;
    fsid_t fsid;
} Identity;

static double now_us(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1e6 + t.tv_nsec / 1e3;
}

// Identidade da pasta pelo caminho (getattrlist) ou pelo descritor (fgetattrlist).
static Identity identity(const char *path, int fd) {
    Identity id = {0};
    struct attrlist al = {0};
    al.bitmapcount = ATTR_BIT_MAP_COUNT;
    al.commonattr = ATTR_CMN_FSID | ATTR_CMN_CRTIME | ATTR_CMN_FILEID;
    struct __attribute__((packed)) {
        uint32_t len;
        fsid_t fsid;
        struct timespec crtime;
        uint64_t fileid;
    } buf;
    int r = path ? getattrlist(path, &al, &buf, sizeof buf, FSOPT_NOFOLLOW)
                 : fgetattrlist(fd, &al, &buf, sizeof buf, 0);
    if (r != 0) return id;
    id.fsid = buf.fsid;
    id.crtime = buf.crtime;
    id.fileid = buf.fileid;
    // UUID do volume: pedido ao ponto de montagem do volume que contém a pasta.
    struct statfs sf;
    if ((path ? statfs(path, &sf) : fstatfs(fd, &sf)) != 0) return id;
    struct attrlist vl = {0};
    vl.bitmapcount = ATTR_BIT_MAP_COUNT;
    vl.volattr = ATTR_VOL_INFO | ATTR_VOL_UUID;
    struct __attribute__((packed)) { uint32_t len; uuid_t uuid; } vb;
    if (getattrlist(sf.f_mntonname, &vl, &vb, sizeof vb, 0) == 0) memcpy(id.vol, vb.uuid, sizeof(uuid_t));
    id.ok = 1;
    return id;
}

static int same(Identity a, Identity b) {
    return a.ok && b.ok && a.fileid == b.fileid && uuid_compare(a.vol, b.vol) == 0 &&
           a.crtime.tv_sec == b.crtime.tv_sec && a.crtime.tv_nsec == b.crtime.tv_nsec;
}

static int path_from_id_capable(const char *path) {
    struct statfs sf;
    if (statfs(path, &sf) != 0) return -1;
    struct attrlist vl = {0};
    vl.bitmapcount = ATTR_BIT_MAP_COUNT;
    vl.volattr = ATTR_VOL_INFO | ATTR_VOL_CAPABILITIES;
    struct __attribute__((packed)) { uint32_t len; vol_capabilities_attr_t caps; } vb;
    if (getattrlist(sf.f_mntonname, &vl, &vb, sizeof vb, 0) != 0) return -1;
    int valid = (vb.caps.valid[VOL_CAPABILITIES_FORMAT] & VOL_CAP_FMT_PATH_FROM_ID) != 0;
    int has = (vb.caps.capabilities[VOL_CAPABILITIES_FORMAT] & VOL_CAP_FMT_PATH_FROM_ID) != 0;
    return valid ? has : -1;
}

static NSString *flags_text(uint32_t f) {
    NSMutableArray *a = [NSMutableArray array];
    if (f & NOTE_DELETE) [a addObject:@"DELETE"];
    if (f & NOTE_RENAME) [a addObject:@"RENAME"];
    if (f & NOTE_REVOKE) [a addObject:@"REVOKE"];
    if (f & NOTE_WRITE) [a addObject:@"WRITE"];
    if (f & NOTE_ATTRIB) [a addObject:@"ATTRIB"];
    if (f & NOTE_LINK) [a addObject:@"LINK"];
    return a.count ? [a componentsJoinedByString:@","] : @"nenhum";
}

// Expected outcome of a scenario.
typedef enum { EXPECT_PATH, EXPECT_GONE } Expect;

typedef struct {
    const char *root;      // caminho da raiz antes da ação
    Identity id0;
    int fd;                // A2
    int kq;
} Armed;

static Armed arm(const char *root) {
    Armed a = {0};
    a.root = root;
    a.id0 = identity(root, -1);
    a.fd = open(root, O_EVTONLY | O_CLOEXEC);
    a.kq = kqueue();
    struct kevent ev;
    EV_SET(&ev, a.fd, EVFILT_VNODE, EV_ADD | EV_CLEAR,
           NOTE_DELETE | NOTE_RENAME | NOTE_REVOKE | NOTE_WRITE | NOTE_ATTRIB | NOTE_LINK | NOTE_EXTEND, 0, NULL);
    kevent(a.kq, &ev, 1, NULL, 0, NULL);
    return a;
}

static uint32_t drain(int kq) {
    uint32_t all = 0;
    struct kevent out[8];
    struct timespec zero = {0, 0};
    int n;
    while ((n = kevent(kq, NULL, 0, out, 8, &zero)) > 0)
        for (int i = 0; i < n; i++) all |= (uint32_t)out[i].fflags;
    return all;
}

static FILE *g_out;
static const char *g_vol;
static int g_total;

// Resposta crua: o que o mecanismo devolve, sem conferir nada.
static const char *judge_raw(const char *got, Identity id0, Expect ex, const char *expected_path) {
    if (!got) return ex == EXPECT_GONE ? "correto (erro)" : "falhou (erro)";
    Identity there = identity(got, -1);
    int ident = same(there, id0);
    if (ex == EXPECT_GONE) {
        if (ident) return "incorreto (identidade ainda confere)";
        return there.ok ? "PERIGOSO sem conferência (caminho antigo, agora com outra pasta)"
                        : "incorreto (caminho antigo, sem pasta)";
    }
    if (!ident) return there.ok ? "PERIGOSO (caminho com outra pasta)" : "falhou (caminho sem pasta)";
    if (expected_path && strcmp(got, expected_path) != 0) return "caminho diferente do esperado, identidade confere";
    return "correto";
}

// Com conferência: um caminho só é aceito se a identidade nele for a original
// (regra 1 da T6). Caminho recusado conta como "raiz não encontrada".
static const char *judge_verified(const char *got, Identity id0, Expect ex, const char *expected_path) {
    int found = got && same(identity(got, -1), id0);
    if (ex == EXPECT_GONE) return found ? "incorreto (aceitou um caminho)" : "correto (não encontrada)";
    if (!found) return "falhou (não encontrada)";
    if (expected_path && strcmp(got, expected_path) != 0) return "caminho diferente do esperado, identidade confere";
    return "correto";
}

static int g_a2_raw, g_a2_ver, g_a3_ver, g_a3_unsupported;

static void report(const char *scenario, Armed a, Expect ex, const char *expected_path) {
    usleep(300000);
    uint32_t f = drain(a.kq);
    char p2[MAXPATHLEN] = {0};
    double t0 = now_us();
    int r2 = fcntl(a.fd, F_GETPATH, p2);
    double c2 = now_us() - t0;
    int e2 = r2 == -1 ? errno : 0;
    Identity fdid = identity(NULL, a.fd);
    char p3[MAXPATHLEN] = {0};
    fsid_t fsid = a.id0.fsid;
    t0 = now_us();
    ssize_t r3 = fsgetpath(p3, sizeof p3, &fsid, a.id0.fileid);
    double c3 = now_us() - t0;
    int e3 = r3 < 0 ? errno : 0;
    Identity old = identity(a.root, -1);
    const char *oldstate = !old.ok ? "vazio" : same(old, a.id0) ? "mesma raiz" : "OUTRA pasta";

    const char *g2 = r2 == -1 ? NULL : p2, *g3 = r3 < 0 ? NULL : p3;
    const char *j2 = judge_raw(g2, a.id0, ex, expected_path);
    const char *v2 = judge_verified(g2, a.id0, ex, expected_path);
    const char *v3 = e3 == ENOTSUP ? "sem suporte no volume" : judge_verified(g3, a.id0, ex, expected_path);
    g_total++;
    if (strncmp(j2, "correto", 7) == 0) g_a2_raw++;
    if (strncmp(v2, "correto", 7) == 0) g_a2_ver++;
    if (strncmp(v3, "correto", 7) == 0) g_a3_ver++;
    if (e3 == ENOTSUP) g_a3_unsupported++;
    fprintf(g_out, "| %s | %s | %s | %s | `%s` → %s (%.0f µs) | **%s** | `%s` → **%s** (%.0f µs) | %s |\n", g_vol, scenario,
            flags_text(f).UTF8String, oldstate,
            g2 ? g2 : strerror(e2), j2, c2, v2,
            g3 ? g3 : strerror(e3), v3, c3,
            fdid.ok ? (same(fdid, a.id0) ? "confere" : "mudou") : "sem resposta");
    fflush(g_out);
    close(a.fd);
    close(a.kq);
}

static void mk(const char *p) {
    mkdir(p, 0755);
    char f[MAXPATHLEN];
    snprintf(f, sizeof f, "%s/main.rs", p);
    FILE *x = fopen(f, "w");
    if (x) { fputs("fn main() {}\n", x); fclose(x); }
}

static void rmtree(const char *p) {
    [[NSFileManager defaultManager] removeItemAtPath:@(p) error:nil];
}

static int sh(NSString *cmd) { return system(cmd.UTF8String); }

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc < 3) { fprintf(stderr, "uso: root <rótulo> <base> [imagem.dmg] [base-outro-volume]\n"); return 2; }
        g_vol = argv[1];
        NSString *base = @(argv[2]);
        const char *image = argc > 3 && argv[3][0] ? argv[3] : NULL;
        const char *other = argc > 4 ? argv[4] : NULL;
        g_out = stdout;
        rmtree(base.UTF8String);
        [[NSFileManager defaultManager] createDirectoryAtPath:base withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *R = [base stringByAppendingPathComponent:@"projeto"];
        NSString *elsewhere = [base stringByAppendingPathComponent:@"outra-pasta"];
        mkdir(elsewhere.UTF8String, 0755);
        const char *r = R.UTF8String;
        int cap = path_from_id_capable(base.UTF8String);
        fprintf(stderr, "%s: VOL_CAP_FMT_PATH_FROM_ID=%s\n", g_vol, cap < 0 ? "desconhecido" : cap ? "sim" : "não");

        // 1. Renomeada (mesma pasta pai)
        mk(r); Armed a = arm(r);
        NSString *ren = [base stringByAppendingPathComponent:@"projeto-renomeado"];
        rename(r, ren.UTF8String);
        report("renomeada", a, EXPECT_PATH, ren.UTF8String);
        rmtree(ren.UTF8String);

        // 2. Movida (outra pasta do mesmo volume)
        mk(r); a = arm(r);
        NSString *mv = [elsewhere stringByAppendingPathComponent:@"projeto"];
        rename(r, mv.UTF8String);
        report("movida", a, EXPECT_PATH, mv.UTF8String);

        // 3. Movida e outra pasta criada no caminho antigo
        rmtree(mv.UTF8String);
        mk(r); a = arm(r);
        rename(r, mv.UTF8String);
        mk(r);
        report("movida + outra pasta no caminho antigo", a, EXPECT_PATH, mv.UTF8String);
        rmtree(mv.UTF8String); rmtree(r);

        // 3b. Pasta acima da raiz renomeada: a raiz muda de caminho sem ser tocada
        {
            NSString *up = [base stringByAppendingPathComponent:@"acima"];
            NSString *inner = [up stringByAppendingPathComponent:@"projeto"];
            mkdir(up.UTF8String, 0755); mk(inner.UTF8String);
            a = arm(inner.UTF8String);
            NSString *up2 = [base stringByAppendingPathComponent:@"acima-renomeada"];
            rename(up.UTF8String, up2.UTF8String);
            report("pasta acima renomeada", a, EXPECT_PATH, [up2 stringByAppendingPathComponent:@"projeto"].UTF8String);
            rmtree(up2.UTF8String);
        }

        // 4. Enviada ao Lixo (NSFileManager, como o Finder)
        mk(r); a = arm(r);
        NSURL *trashed = nil; NSError *err = nil;
        BOOL ok = [[NSFileManager defaultManager] trashItemAtURL:[NSURL fileURLWithPath:R] resultingItemURL:&trashed error:&err];
        if (ok) {
            report("enviada ao Lixo", a, EXPECT_PATH, trashed.path.UTF8String);
            rmtree(trashed.path.UTF8String);
        } else {
            fprintf(g_out, "| %s | enviada ao Lixo | — | — | não executado: %s | — | — | — |\n", g_vol, err.localizedDescription.UTF8String);
            close(a.fd); close(a.kq); rmtree(r);
        }

        // 5. Excluída
        mk(r); a = arm(r);
        rmtree(r);
        report("excluída", a, EXPECT_GONE, NULL);

        // 6. Excluída e outra pasta criada no mesmo caminho
        mk(r); a = arm(r);
        rmtree(r);
        mk(r);
        report("excluída + outra pasta no mesmo caminho", a, EXPECT_GONE, NULL);
        rmtree(r);

        // 6b. Excluir e recriar 50 vezes: a pasta nova alguma vez tem a identidade da antiga?
        {
            int collide_id = 0, collide_all = 0;
            for (int i = 0; i < 50; i++) {
                mk(r);
                Identity before = identity(r, -1);
                rmtree(r);
                mk(r);
                Identity after = identity(r, -1);
                if (before.fileid == after.fileid) collide_id++;
                if (same(before, after)) collide_all++;
                rmtree(r);
            }
            fprintf(g_out, "| %s | excluída + recriada, 50 vezes (só a identidade) | — | — | identificador repetido %d/50; identidade completa repetida **%d/50** | — | — | — |\n",
                    g_vol, collide_id, collide_all);
        }

        // 7. Movida para outro volume (cópia + exclusão: outra identidade)
        if (other) {
            mk(r); a = arm(r);
            NSString *dst = [@(other) stringByAppendingPathComponent:@"projeto-movido"];
            rmtree(dst.UTF8String);
            [[NSFileManager defaultManager] moveItemAtPath:R toPath:dst error:nil];
            report("movida para outro volume", a, EXPECT_GONE, NULL);
            rmtree(dst.UTF8String);
        }

        // 8. Identidade depois de remontar o volume (só imagem)
        if (image) {
            mk(r);
            Identity before = identity(r, -1);
            struct statfs sf; statfs(r, &sf);
            NSString *mnt = @(sf.f_mntonname);
            sh([NSString stringWithFormat:@"hdiutil detach -quiet '%@'", mnt]);
            sh([NSString stringWithFormat:@"hdiutil attach -quiet -nobrowse -mountpoint '%@' '%s'", mnt, image]);
            Identity after = identity(r, -1);
            fprintf(g_out, "| %s | volume remontado (só a identidade) | — | %s | identificador %llu → %llu, criação %s, UUID %s | — | — | — |\n",
                    g_vol, same(before, after) ? "mesma raiz" : "identidade MUDOU",
                    before.fileid, after.fileid,
                    before.crtime.tv_sec == after.crtime.tv_sec && before.crtime.tv_nsec == after.crtime.tv_nsec ? "igual" : "diferente",
                    uuid_compare(before.vol, after.vol) == 0 ? "igual" : "diferente");

            // 9. Volume ejetado com A2 armado
            a = arm(r);
            sh([NSString stringWithFormat:@"hdiutil detach -quiet '%@'", mnt]);
            report("volume ejetado", a, EXPECT_GONE, NULL);
            sh([NSString stringWithFormat:@"hdiutil attach -quiet -nobrowse -mountpoint '%@' '%s'", mnt, image]);
            rmtree(base.UTF8String);
        } else {
            rmtree(base.UTF8String);
        }
        fprintf(stderr, "%s: cenários=%d | A2 cru corretos=%d | A2 com conferência corretos=%d | A3 com conferência corretos=%d (sem suporte em %d)\n",
                g_vol, g_total, g_a2_raw, g_a2_ver, g_a3_ver, g_a3_unsupported);
    }
    return 0;
}
