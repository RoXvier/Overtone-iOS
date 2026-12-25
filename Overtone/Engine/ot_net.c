#include "ot_net.h"
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <unistd.h>
#include <netdb.h>
#include <pthread.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <smb2/smb2.h>
#include <smb2/libsmb2.h>
#include <smb2/libsmb2-raw.h>
#include <smb2/libsmb2-dcerpc-srvsvc.h>
#include <libssh2.h>
#include <libssh2_sftp.h>

struct OTNet { int kind; bool shares, dead; struct smb2_context *smb; int fd; LIBSSH2_SESSION *ssh; LIBSSH2_SFTP *sftp; char *password; };
struct OTNetFile { OTNet *net; struct smb2fh *fh; LIBSSH2_SFTP_HANDLE *h; int64_t at; uint32_t chunk; };

static void say(char *err, int n, const char *t) { if (err && n > 0) snprintf(err, n, "%s", t && *t ? t : "?"); }
static pthread_once_t once = PTHREAD_ONCE_INIT;
static void start(void) { signal(SIGPIPE, SIG_IGN); libssh2_init(0); }

static int dial(const char *host, int port, int seconds, char *err, int errlen) {
    struct addrinfo hint = {0}, *all = NULL; char p[16]; snprintf(p, sizeof p, "%d", port); hint.ai_socktype = SOCK_STREAM;
    int r = getaddrinfo(host, p, &hint, &all); if (r) { say(err, errlen, gai_strerror(r)); return -1; }
    int fd = -1, last = ECONNREFUSED;
    for (struct addrinfo *a = all; a; a = a->ai_next) {
        fd = socket(a->ai_family, a->ai_socktype, a->ai_protocol); if (fd < 0) { last = errno; continue; }
        int fl = fcntl(fd, F_GETFL, 0); fcntl(fd, F_SETFL, fl | O_NONBLOCK); int ok = connect(fd, a->ai_addr, a->ai_addrlen) == 0;
        if (!ok && errno == EINPROGRESS) { struct pollfd q = {fd, POLLOUT, 0}; int e = 0; socklen_t l = sizeof e; if (poll(&q, 1, seconds * 1000) > 0 && getsockopt(fd, SOL_SOCKET, SO_ERROR, &e, &l) == 0) { ok = e == 0; if (e) last = e; } else last = ETIMEDOUT; } else if (!ok) last = errno;
        if (ok) { fcntl(fd, F_SETFL, fl); int one = 1; setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
#ifdef SO_NOSIGPIPE
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
#endif
            break; }
        close(fd); fd = -1;
    }
    freeaddrinfo(all); if (fd < 0) say(err, errlen, strerror(last)); return fd;
}

// ---- SMB
struct reply { bool done, given_up; int status; void *data; struct smb2_stat_64 st; }; // on the heap: an answer may still come after we stopped waiting
static void arrived(struct smb2_context *s, int status, void *data, void *cb) { (void)s; struct reply *w = cb; if (w->given_up) { free(w); return; } w->done = true; w->status = status; w->data = data; }
static void opened(struct smb2_context *s, int status, void *data, void *cb) { arrived(s, status, data, *(struct reply **)cb); } // the library frees what `cb` points to together with the folder
// Waits for the answer to a request that is on its way. The library's own waiting functions touch freed memory when a connection dies
// under them, so none of them is used once connected; after a failure here the connection is only ever thrown away.
static int turn(OTNet *n, struct reply *w, int started, int seconds, struct reply *out) {
    if (started < 0) { free(w); return started; }
    struct smb2_context *s = n->smb; int left = seconds * 5;
    while (!w->done) {
        struct pollfd p = {smb2_get_fd(s), smb2_which_events(s), 0}; int r = poll(&p, 1, 200);
        if ((r < 0 && errno != EINTR) || (r == 0 && --left <= 0)) { w->given_up = true; n->dead = true; return -ETIMEDOUT; }
        if (r > 0 && smb2_service(s, p.revents) < 0) { n->dead = true; if (!w->done) { w->given_up = true; return -EIO; } }
    }
    *out = *w; free(w); return out->status;
}
#define ASK(n, seconds, out, call) ({ struct reply *w = calloc(1, sizeof *w); int begun_ = (n)->dead ? -EIO : (call); turn(n, w, begun_, seconds, out); })
static int smb_code(int e) { if (e > 0) e = -e; switch (-e) { case ENOENT: case ENOTDIR: case ENODEV: return OT_NET_MISSING; case EACCES: case EPERM: return OT_NET_DENIED; default: return OT_NET_BROKEN; } }
static OTNet *smb_try(const OTNetLogin *l, int version, int *code, char *err, int errlen) {
    *code = OT_NET_OK;
    struct smb2_context *s = smb2_init_context(); if (!s) { *code = OT_NET_BROKEN; return NULL; }
    char host[300]; bool six = strchr(l->host, ':') != NULL; if (l->port && l->port != 445) snprintf(host, sizeof host, six ? "[%s]:%d" : "%s:%d", l->host, l->port); else snprintf(host, sizeof host, six ? "[%s]" : "%s", l->host);
    const char *user = l->user && *l->user ? l->user : "Guest", *cut = strchr(user, '\\'); if (cut) { char d[128]; snprintf(d, sizeof d, "%.*s", (int)(cut - user), user); smb2_set_domain(s, d); user = cut + 1; }
    smb2_set_timeout(s, 20); if (version) smb2_set_version(s, version); smb2_set_user(s, user); smb2_set_password(s, l->password ? l->password : "");
    bool shares = !l->share || !*l->share; int r = smb2_connect_share(s, host, shares ? "IPC$" : l->share, user);
    if (r < 0) {
        const char *t = smb2_get_error(s); say(err, errlen, t); uint32_t n = (uint32_t)smb2_get_nterror(s);
        *code = n == 0xC00000CC || n == 0xC00000CB ? OT_NET_MISSING : n == 0xC0000022 && !shares ? OT_NET_DENIED : n == 0xC000006D || n == 0xC000006E || n == 0xC0000064 || n == 0xC000006A || n == 0xC0000022 || n == 0xC0000072 || n == 0xC0000234 || n == 0xC0000071 || r == -ECONNREFUSED || r == -EACCES ? OT_NET_LOGIN : OT_NET_BROKEN;
        smb2_destroy_context(s); return NULL;
    }
    OTNet *n = calloc(1, sizeof *n); n->kind = OT_NET_SMB; n->shares = shares; n->smb = s; n->fd = -1; return n;
}
static OTNet *smb_open(const OTNetLogin *l, int *code, char *err, int errlen) {
    // knock first: the library itself waits very long for a machine that is switched off
    int fd = dial(l->host, l->port ? l->port : 445, 8, err, errlen); if (fd < 0) { *code = OT_NET_UNREACHABLE; return NULL; } close(fd);
    if (l->user && *l->user) return smb_try(l, 0, code, err, errlen);
    // a guest has no key to sign with, which the newest protocol version insists on
    static const int older[] = {SMB2_VERSION_0302, SMB2_VERSION_0210, 0}; OTNet *n = NULL; for (int i = 0; i < 3 && !n; i++) n = smb_try(l, older[i], code, err, errlen); return n;
}
static int smb_shares(OTNet *n, void *ctx, OTNetEntry each, char *err, int errlen) {
    struct reply a = {0}; int r = ASK(n, 20, &a, smb2_share_enum_async(n->smb, SHARE_INFO_1, arrived, w));
    if (r != 0) { say(err, errlen, smb2_get_error(n->smb)); return smb_code(r); }
    struct srvsvc_NetrShareEnum_rep *p = a.data;
    if (p) { struct srvsvc_SHARE_INFO_1_CONTAINER *c = &p->ses.ShareInfo.Level1; for (uint32_t i = 0; c->Buffer && i < c->EntriesRead; i++) { struct srvsvc_SHARE_INFO_1 *x = &c->Buffer->share_info_1[i]; if ((x->type & 0xFFFF) == 0 && !(x->type & 0x80000000) && x->netname.utf8) each(ctx, x->netname.utf8, true, 0, 0); } smb2_free_data(n->smb, p); }
    return OT_NET_OK;
}

// ---- SFTP
static void base64(const unsigned char *d, int n, char *o) { static const char t[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"; int i; for (i = 0; i < n; i += 3) { unsigned v = d[i] << 16 | (i + 1 < n ? d[i + 1] << 8 : 0) | (i + 2 < n ? d[i + 2] : 0); *o++ = t[v >> 18]; *o++ = t[v >> 12 & 63]; if (i + 1 < n) *o++ = t[v >> 6 & 63]; if (i + 2 < n) *o++ = t[v & 63]; } *o = 0; }
static LIBSSH2_USERAUTH_KBDINT_RESPONSE_FUNC(answer) { (void)name; (void)name_len; (void)instruction; (void)instruction_len; OTNet *n = *abstract; for (int i = 0; i < num_prompts; i++) { (void)prompts; responses[i].text = strdup(n->password ? n->password : ""); responses[i].length = (unsigned)strlen(responses[i].text); } }
static OTNet *ssh_open(const OTNetLogin *l, char *print, int cap, int *code, char *err, int errlen) {
    OTNet *n = calloc(1, sizeof *n); n->kind = OT_NET_SFTP; n->password = strdup(l->password ? l->password : "");
    n->fd = dial(l->host, l->port ? l->port : 22, 10, err, errlen); if (n->fd < 0) { *code = OT_NET_UNREACHABLE; ot_net_close(n); return NULL; }
    char *t = NULL; *code = OT_NET_BROKEN; n->ssh = libssh2_session_init_ex(NULL, NULL, NULL, n); if (!n->ssh) { ot_net_close(n); return NULL; }
    libssh2_session_set_blocking(n->ssh, 1); libssh2_session_set_timeout(n->ssh, 20000);
    if (libssh2_session_handshake(n->ssh, n->fd)) { libssh2_session_last_error(n->ssh, &t, NULL, 0); say(err, errlen, t); ot_net_close(n); return NULL; }
    const char *h = libssh2_hostkey_hash(n->ssh, LIBSSH2_HOSTKEY_HASH_SHA256); char p[64] = ""; if (h) base64((const unsigned char *)h, 32, p); if (print && cap > 0) snprintf(print, cap, "%s", p);
    if (!h || (l->fingerprint && *l->fingerprint && strcmp(l->fingerprint, p))) { *code = OT_NET_HOSTKEY; say(err, errlen, p); ot_net_close(n); return NULL; } // before any password leaves the device
    const char *u = l->user ? l->user : ""; unsigned ul = (unsigned)strlen(u); int r = -1; const char *ways = libssh2_userauth_list(n->ssh, u, ul); bool in = libssh2_userauth_authenticated(n->ssh);
    if (!in && l->key && *l->key) { r = libssh2_userauth_publickey_frommemory(n->ssh, u, ul, NULL, 0, l->key, strlen(l->key), n->password); in = r == 0; }
    else if (!in) {
        if (!ways || strstr(ways, "password")) { r = libssh2_userauth_password_ex(n->ssh, u, ul, n->password, (unsigned)strlen(n->password), NULL); in = r == 0; }
        if (!in && ways && strstr(ways, "keyboard-interactive")) { r = libssh2_userauth_keyboard_interactive_ex(n->ssh, u, ul, answer); in = r == 0; }
    }
    if (!in) { libssh2_session_last_error(n->ssh, &t, NULL, 0); say(err, errlen, t); *code = OT_NET_LOGIN; ot_net_close(n); return NULL; }
    n->sftp = libssh2_sftp_init(n->ssh); if (!n->sftp) { libssh2_session_last_error(n->ssh, &t, NULL, 0); say(err, errlen, t); ot_net_close(n); return NULL; }
    return n;
}
// Nobody answers any more: closing things politely must not wait for them again.
static void lost(OTNet *n) { n->dead = true; if (n->ssh) libssh2_session_set_timeout(n->ssh, 20); }
static int sftp_code(OTNet *n, char *err, int errlen) {
    if (libssh2_session_last_errno(n->ssh) == LIBSSH2_ERROR_SFTP_PROTOCOL) { unsigned long e = libssh2_sftp_last_error(n->sftp); if (e == LIBSSH2_FX_NO_SUCH_FILE || e == LIBSSH2_FX_NO_SUCH_PATH) return OT_NET_MISSING; if (e == LIBSSH2_FX_PERMISSION_DENIED) return OT_NET_DENIED; }
    char *t = NULL; libssh2_session_last_error(n->ssh, &t, NULL, 0); say(err, errlen, t); lost(n); return OT_NET_BROKEN;
}

OTNet *ot_net_open(const OTNetLogin *l, char *print, int cap, int *code, char *err, int errlen) {
    pthread_once(&once, start); if (print && cap > 0) *print = 0; *code = OT_NET_OK; return l->kind == OT_NET_SMB ? smb_open(l, code, err, errlen) : ssh_open(l, print, cap, code, err, errlen);
}
void ot_net_close(OTNet *n) {
    if (!n) return;
    if (n->smb) { struct reply a; if (!n->dead) ASK(n, 2, &a, smb2_disconnect_share_async(n->smb, arrived, w)); smb2_destroy_context(n->smb); }
    if (n->ssh) { if (!n->dead) libssh2_session_set_timeout(n->ssh, 2000); if (n->sftp) libssh2_sftp_shutdown(n->sftp); libssh2_session_disconnect(n->ssh, "bye"); libssh2_session_free(n->ssh); }
    if (n->fd >= 0) close(n->fd); if (n->password) { memset(n->password, 0, strlen(n->password)); free(n->password); } free(n);
}

int ot_net_list(OTNet *n, const char *path, void *ctx, OTNetEntry each, char *err, int errlen) {
    if (n->kind == OT_NET_SMB) {
        if (n->dead) { say(err, errlen, "connection lost"); return OT_NET_BROKEN; }
        if (n->shares) return smb_shares(n, ctx, each, err, errlen);
        struct reply a = {0}, **cell = malloc(sizeof *cell); int r = ASK(n, 30, &a, (*cell = w, smb2_opendir_async(n->smb, path, opened, cell))); struct smb2dir *d = a.data;
        if (r || !d) { say(err, errlen, smb2_get_error(n->smb)); return smb_code(r ? r : -EIO); }
        struct smb2dirent *e; while ((e = smb2_readdir(n->smb, d))) { if (!strcmp(e->name, ".") || !strcmp(e->name, "..")) continue; each(ctx, e->name, e->st.smb2_type == SMB2_TYPE_DIRECTORY, (int64_t)e->st.smb2_size, (int64_t)e->st.smb2_mtime); }
        smb2_closedir(n->smb, d); return OT_NET_OK;
    }
    LIBSSH2_SFTP_HANDLE *h = libssh2_sftp_opendir(n->sftp, *path ? path : "."); if (!h) return sftp_code(n, err, errlen);
    char name[1100]; LIBSSH2_SFTP_ATTRIBUTES a; int r, code = OT_NET_OK;
    struct item { char *name; int64_t size, time; bool dir, link; } *all = NULL; size_t count = 0, room = 0;
    while ((r = libssh2_sftp_readdir_ex(h, name, sizeof name - 1, NULL, 0, &a)) > 0) {
        name[r] = 0; if (!strcmp(name, ".") || !strcmp(name, "..")) continue;
        if (count == room) { room = room ? room * 2 : 64; all = realloc(all, room * sizeof *all); }
        bool perm = a.flags & LIBSSH2_SFTP_ATTR_PERMISSIONS; all[count++] = (struct item){strdup(name), a.flags & LIBSSH2_SFTP_ATTR_SIZE ? (int64_t)a.filesize : 0, a.flags & LIBSSH2_SFTP_ATTR_ACMODTIME ? (int64_t)a.mtime : 0, perm && LIBSSH2_SFTP_S_ISDIR(a.permissions), perm && LIBSSH2_SFTP_S_ISLNK(a.permissions)};
    }
    if (r < 0) code = sftp_code(n, err, errlen); libssh2_sftp_closedir(h);
    for (size_t i = 0; i < count; i++) { // follow links, so a linked music folder opens like any other
        if (all[i].link && code == OT_NET_OK) { char p[4096]; snprintf(p, sizeof p, "%s%s%s", path, *path && path[strlen(path) - 1] != '/' ? "/" : "", all[i].name); if (libssh2_sftp_stat(n->sftp, p, &a) == 0) { all[i].dir = LIBSSH2_SFTP_S_ISDIR(a.permissions); all[i].size = (int64_t)a.filesize; } }
        if (code == OT_NET_OK) each(ctx, all[i].name, all[i].dir, all[i].size, all[i].time); free(all[i].name);
    }
    free(all); return code;
}

OTNetFile *ot_net_file(OTNet *n, const char *path, int64_t *size, int *code, char *err, int errlen) {
    OTNetFile *f = calloc(1, sizeof *f); f->net = n; *code = OT_NET_OK;
    if (n->kind == OT_NET_SMB) {
        struct reply a = {0}; int r = ASK(n, 20, &a, smb2_open_async(n->smb, path, O_RDONLY, arrived, w)); if (r == 0) { f->fh = a.data; r = ASK(n, 20, &a, smb2_fstat_async(n->smb, f->fh, &w->st, arrived, w)); }
        if (!f->fh || r < 0) { say(err, errlen, smb2_get_error(n->smb)); uint32_t e = (uint32_t)smb2_get_nterror(n->smb); *code = e == 0xC0000034 || e == 0xC000003A ? OT_NET_MISSING : e == 0xC0000022 ? OT_NET_DENIED : OT_NET_BROKEN; if (f->fh) ASK(n, 5, &a, smb2_close_async(n->smb, f->fh, arrived, w)); free(f); return NULL; }
        *size = (int64_t)a.st.smb2_size; f->chunk = smb2_get_max_read_size(n->smb); if (!f->chunk) f->chunk = 65536; return f;
    }
    f->h = libssh2_sftp_open(n->sftp, path, LIBSSH2_FXF_READ, 0); LIBSSH2_SFTP_ATTRIBUTES a;
    if (!f->h || libssh2_sftp_fstat(f->h, &a)) { *code = sftp_code(n, err, errlen); if (f->h) libssh2_sftp_close(f->h); free(f); return NULL; }
    *size = (int64_t)a.filesize; return f;
}
int ot_net_read(OTNetFile *f, int64_t off, uint8_t *dst, int n) {
    int got = 0;
    while (got < n) {
        int r;
        if (f->fh) { uint32_t k = (uint32_t)(n - got); if (k > f->chunk) k = f->chunk; struct reply a; r = ASK(f->net, 20, &a, smb2_pread_async(f->net->smb, f->fh, dst + got, k, (uint64_t)(off + got), arrived, w)); }
        else { if (f->at != off + got) { libssh2_sftp_seek64(f->h, (libssh2_uint64_t)(off + got)); f->at = off + got; } r = (int)libssh2_sftp_read(f->h, (char *)dst + got, (size_t)(n - got)); if (r > 0) f->at += r; if (r < 0) sftp_code(f->net, NULL, 0); }
        if (r < 0) return got ? got : -1; if (r == 0) break; got += r;
    }
    return got;
}
void ot_net_file_close(OTNetFile *f) { if (!f) return; if (f->fh) { struct reply a; ASK(f->net, 5, &a, smb2_close_async(f->net->smb, f->fh, arrived, w)); } if (f->h) libssh2_sftp_close(f->h); free(f); }
