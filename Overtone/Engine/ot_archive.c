// Unpacks zip / 7z / rar / tar through the system's libarchive (declared here because the SDK ships no header for it).
#include "ot.h"
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <errno.h>
#include <limits.h>
#include <locale.h>
#ifdef __APPLE__
#include <xlocale.h>
#endif
struct archive; struct archive_entry;
struct archive *archive_read_new(void);
int archive_read_free(struct archive *);
int archive_read_support_filter_all(struct archive *);
int archive_read_support_format_all(struct archive *);
int archive_read_open_filename(struct archive *, const char *, size_t);
int archive_read_next_header(struct archive *, struct archive_entry **);
int archive_read_data_block(struct archive *, const void **, size_t *, int64_t *);
int64_t archive_filter_bytes(struct archive *, int);
const char *archive_entry_pathname(struct archive_entry *);
const char *archive_entry_pathname_utf8(struct archive_entry *);
unsigned int archive_entry_filetype(struct archive_entry *) __asm__(
#ifdef __APPLE__
"_"
#endif
"archive_entry_filetype");
const char *archive_error_string(struct archive *);

static void make_parents(char *path, size_t from) { for (char *p = path + from; *p; p++) if (*p == '/') { *p = 0; mkdir(path, 0755); *p = '/'; } }

static int extract(const char *file, const char *dest, void *ctx, OTNameFn name, OTProgressFn progress, char *err, int errlen) {
    struct archive *a = archive_read_new(); if (!a) return -1;
    archive_read_support_filter_all(a); archive_read_support_format_all(a);
    int count = 0; struct stat st; double total = stat(file, &st) == 0 && st.st_size > 0 ? (double)st.st_size : 1;
    if (archive_read_open_filename(a, file, 1 << 18) != 0) { if (err) snprintf(err, errlen, "%s", archive_error_string(a) ? archive_error_string(a) : "unreadable"); archive_read_free(a); return -1; }
    struct archive_entry *e; int r;
    while ((r = archive_read_next_header(a, &e)) == 0 || r == -20) { // -20 = usable with a warning
        if ((archive_entry_filetype(e) & 0170000) != 0100000) continue;
        const char *raw = archive_entry_pathname(e); if (!raw || !*raw) raw = archive_entry_pathname_utf8(e); if (!raw) continue;
        char rel[1024] = ""; if (!name(ctx, raw, rel, sizeof rel) || !*rel || strstr(rel, "..") || rel[0] == '/') continue;
        char path[PATH_MAX]; if (snprintf(path, sizeof path, "%s/%s", dest, rel) >= (int)sizeof path) continue; make_parents(path, strlen(dest) + 1);
        FILE *o = fopen(path, "wb"); if (!o) continue;
        const void *b; size_t n; int64_t off; int64_t at = 0; int bad = 0;
        while ((r = archive_read_data_block(a, &b, &n, &off)) == 0) { if (!n) continue; if (off != at && fseeko(o, off, SEEK_SET)) { bad = 1; break; } if (fwrite(b, 1, n, o) != n) { bad = 1; break; } at = off + (int64_t)n; if (progress && !progress(ctx, (double)archive_filter_bytes(a, -1) / total)) { bad = 2; break; } }
        fclose(o); if (r != 1) bad = bad ? bad : 1;
        if (bad) { remove(path); if (bad == 2 || r < -20) { if (err) snprintf(err, errlen, "%s", bad == 2 ? "cancelled" : archive_error_string(a) ? archive_error_string(a) : "damaged archive"); archive_read_free(a); return bad == 2 ? count : count ? count : -1; } } else count++;
    }
    if (r < -20 && !count) { if (err) snprintf(err, errlen, "%s", archive_error_string(a) ? archive_error_string(a) : "damaged archive"); count = -1; }
    archive_read_free(a); return count;
}

// libarchive converts names to the thread's character set and drops those that don't fit, so give it UTF-8 while it works.
int ot_extract(const char *file, const char *dest, void *ctx, OTNameFn name, OTProgressFn progress, char *err, int errlen) {
    static const char *names[] = {"UTF-8", "en_US.UTF-8", "C.UTF-8"}; locale_t l = 0; for (int i = 0; i < 3 && !l; i++) l = newlocale(LC_CTYPE_MASK, names[i], 0);
    locale_t old = l ? uselocale(l) : 0; int n = extract(file, dest, ctx, name, progress, err, errlen); if (l) { uselocale(old); freelocale(l); } return n;
}
