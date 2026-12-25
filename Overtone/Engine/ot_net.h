// Files on Windows shares (SMB 2/3) and SSH servers (SFTP). One OTNet is one connection; calls block and must not overlap.
#ifndef OT_NET_H
#define OT_NET_H
#include <stdint.h>
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif
enum { OT_NET_SMB = 0, OT_NET_SFTP = 1 };
enum { OT_NET_OK = 0, OT_NET_UNREACHABLE, OT_NET_LOGIN, OT_NET_MISSING, OT_NET_HOSTKEY, OT_NET_DENIED, OT_NET_BROKEN };
typedef struct OTNet OTNet;
typedef struct OTNetFile OTNetFile;
typedef struct OTNetLogin {
    int kind, port;               // port 0 = the usual one
    const char *host, *share;     // share: SMB only, "" lists the shares
    const char *user, *password;  // SMB users may be written DOMAIN\user
    const char *key;              // SFTP: private key text, "" = use the password; the password then opens the key
    const char *fingerprint;      // SFTP: what the host key must be, "" = accept and report
} OTNetLogin;
OTNet *ot_net_open(const OTNetLogin *, char *fingerprint, int cap, int *code, char *err, int errlen);
void ot_net_close(OTNet *);
typedef void (*OTNetEntry)(void *ctx, const char *name, bool folder, int64_t size, int64_t modified);
int ot_net_list(OTNet *, const char *path, void *ctx, OTNetEntry each, char *err, int errlen);           // OT_NET_… code
OTNetFile *ot_net_file(OTNet *, const char *path, int64_t *size, int *code, char *err, int errlen);
int ot_net_read(OTNetFile *, int64_t offset, uint8_t *dst, int n);                                        // bytes, 0 = end, <0 = error
void ot_net_file_close(OTNetFile *);
#ifdef __cplusplus
}
#endif
#endif
