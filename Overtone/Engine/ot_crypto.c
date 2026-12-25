#include "ot_crypto.h"
#include <string.h>
#include <stdlib.h>
#ifdef __APPLE__
#include <CommonCrypto/CommonCrypto.h>
static bool crypt(CCOperation op, CCOptions o, const uint8_t *key, uint8_t *buf, size_t n) { size_t moved = 0; return n % 16 == 0 && (n == 0 || CCCrypt(op, kCCAlgorithmAES, o, key, 16, NULL, buf, n, buf, n, &moved) == kCCSuccess); }
bool ot_aes_ecb(const uint8_t *key, bool enc, uint8_t *buf, size_t n) { return crypt(enc ? kCCEncrypt : kCCDecrypt, kCCOptionECBMode, key, buf, n); }
bool ot_aes_cbc_decrypt(const uint8_t *key, uint8_t *buf, size_t n) { return crypt(kCCDecrypt, 0, key, buf, n); }
bool ot_pbkdf2_sha512(const char *p, size_t pn, const uint8_t *s, size_t sn, int rounds, uint8_t *out, size_t n) { return CCKeyDerivationPBKDF(kCCPBKDF2, p, pn, s, sn, kCCPRFHmacAlgSHA512, (unsigned)rounds, out, n) == kCCSuccess; }
static void sha256(const uint8_t *d, size_t n, uint8_t *out) { CC_SHA256(d, (CC_LONG)n, out); }
#else
#include <openssl/evp.h>
#include <openssl/sha.h>
static bool crypt(const EVP_CIPHER *c, bool enc, const uint8_t *key, uint8_t *buf, size_t n) { if (n % 16) return false; if (!n) return true; static const uint8_t iv[16]; EVP_CIPHER_CTX *x = EVP_CIPHER_CTX_new(); int a = 0, b = 0; bool ok = EVP_CipherInit_ex(x, c, NULL, key, iv, enc) && EVP_CIPHER_CTX_set_padding(x, 0) && EVP_CipherUpdate(x, buf, &a, buf, (int)n) && EVP_CipherFinal_ex(x, buf + a, &b); EVP_CIPHER_CTX_free(x); return ok; }
bool ot_aes_ecb(const uint8_t *key, bool enc, uint8_t *buf, size_t n) { return crypt(EVP_aes_128_ecb(), enc, key, buf, n); }
bool ot_aes_cbc_decrypt(const uint8_t *key, uint8_t *buf, size_t n) { return crypt(EVP_aes_128_cbc(), false, key, buf, n); }
bool ot_pbkdf2_sha512(const char *p, size_t pn, const uint8_t *s, size_t sn, int rounds, uint8_t *out, size_t n) { return PKCS5_PBKDF2_HMAC(p, (int)pn, s, (int)sn, rounds, EVP_sha512(), (int)n, out) == 1; }
static void sha256(const uint8_t *d, size_t n, uint8_t *out) { SHA256(d, n, out); }
#endif

bool ot_aes_ctr(const uint8_t *key, const uint8_t *nonce, int64_t offset, uint8_t *buf, size_t n) {
    uint8_t pad[4096]; size_t done = 0; uint64_t block = (uint64_t)offset / 16; size_t skip = (size_t)(offset % 16);
    while (done < n) {
        for (size_t i = 0; i < sizeof pad; i += 16, block++) { memcpy(pad + i, nonce, 8); for (int j = 0; j < 8; j++) pad[i + 8 + j] = (uint8_t)(block >> (56 - 8 * j)); }
        if (!ot_aes_ecb(key, true, pad, sizeof pad)) return false;
        size_t k = sizeof pad - skip; if (k > n - done) k = n - done;
        for (size_t i = 0; i < k; i++) buf[done + i] ^= pad[skip + i];
        done += k; skip = 0;
    }
    return true;
}

void ot_mega_legacy_key(const uint8_t *pass, size_t n, uint8_t *out) {
    static const uint8_t start[16] = {0x93, 0xC4, 0x67, 0xE3, 0x7D, 0xB0, 0xC7, 0xA4, 0xD1, 0xBE, 0x3F, 0x81, 0x01, 0x52, 0xCB, 0x56};
    size_t parts = (n + 15) / 16; uint8_t *keys = calloc(parts ? parts : 1, 16); memcpy(keys, pass, n); memcpy(out, start, 16);
    for (int i = 0; i < 65536; i++) for (size_t j = 0; j < parts; j++) ot_aes_ecb(keys + j * 16, true, out, 16);
    free(keys);
}

bool ot_hashcash(const uint8_t *token, uint32_t threshold, volatile bool *stop, uint8_t *prefix) {
    const size_t copies = 262144, len = 4 + copies * 48; uint8_t *b = malloc(len); if (!b) return false;
    memset(b, 0, 4); for (size_t i = 0; i < copies; i++) memcpy(b + 4 + i * 48, token, 48);
    bool ok = false;
    while (!(stop && *stop)) {
        int j = 0; for (; j < 4; j++) if (++b[j]) break; if (j == 4) break;
        uint8_t h[32]; sha256(b, len, h);
        if (((uint32_t)h[0] << 24 | (uint32_t)h[1] << 16 | (uint32_t)h[2] << 8 | h[3]) <= threshold) { memcpy(prefix, b, 4); ok = true; break; }
    }
    free(b); return ok;
}

// ---- big numbers: 64-bit limbs, least significant first, Montgomery form
enum { LIMBS = 64 };
typedef unsigned __int128 u128;
static void load(uint64_t *a, const uint8_t *b, size_t n) { memset(a, 0, LIMBS * 8); for (size_t i = 0; i < n; i++) { size_t k = n - 1 - i; if (i / 8 < LIMBS) a[i / 8] |= (uint64_t)b[k] << (8 * (i % 8)); } }
static int cmp(const uint64_t *a, const uint64_t *b, int k) { for (int i = k - 1; i >= 0; i--) if (a[i] != b[i]) return a[i] > b[i] ? 1 : -1; return 0; }
static void sub(uint64_t *a, const uint64_t *b, int k) { uint64_t c = 0; for (int i = 0; i < k; i++) { u128 d = (u128)a[i] - b[i] - c; a[i] = (uint64_t)d; c = (uint64_t)(d >> 64) & 1; } }
static void mont(uint64_t *r, const uint64_t *a, const uint64_t *b, const uint64_t *m, uint64_t inv, int k) {
    uint64_t t[LIMBS + 2] = {0};
    for (int i = 0; i < k; i++) {
        uint64_t c = 0; for (int j = 0; j < k; j++) { u128 x = (u128)a[j] * b[i] + t[j] + c; t[j] = (uint64_t)x; c = (uint64_t)(x >> 64); }
        u128 x = (u128)t[k] + c; t[k] = (uint64_t)x; t[k + 1] = (uint64_t)(x >> 64);
        uint64_t q = t[0] * inv; x = (u128)q * m[0] + t[0]; c = (uint64_t)(x >> 64);
        for (int j = 1; j < k; j++) { x = (u128)q * m[j] + t[j] + c; t[j - 1] = (uint64_t)x; c = (uint64_t)(x >> 64); }
        x = (u128)t[k] + c; t[k - 1] = (uint64_t)x; t[k] = t[k + 1] + (uint64_t)(x >> 64);
    }
    if (t[k] || cmp(t, m, k) >= 0) sub(t, m, k);
    memcpy(r, t, (size_t)k * 8);
}
bool ot_modexp(const uint8_t *base, size_t bn, const uint8_t *exp, size_t en, const uint8_t *mod, size_t mn, uint8_t *out) {
    while (mn && !*mod) { *out++ = 0; mod++; mn--; }
    while (bn && !*base) { base++; bn--; }
    if (!mn || mn > LIMBS * 8 || bn > mn || !(mod[mn - 1] & 1)) return false;
    int k = (int)((mn + 7) / 8); uint64_t m[LIMBS], a[LIMBS], r[LIMBS] = {0}, one[LIMBS] = {0};
    load(m, mod, mn); load(a, base, bn); while (cmp(a, m, k) >= 0) sub(a, m, k);   // only ever a few rounds: a < 256·m
    uint64_t inv = 1; for (int i = 0; i < 6; i++) inv *= 2 - m[0] * inv; inv = 0 - inv;
    // R and R² mod m by doubling
    uint64_t x[LIMBS] = {1}; if (cmp(x, m, k) >= 0) memset(x, 0, sizeof x);
    for (int i = 0; i < 128 * k; i++) {
        uint64_t hi = x[k - 1] >> 63; for (int j = k - 1; j > 0; j--) x[j] = x[j] << 1 | x[j - 1] >> 63; x[0] <<= 1;
        if (hi || cmp(x, m, k) >= 0) sub(x, m, k);
        if (i == 64 * k - 1) memcpy(r, x, sizeof r);            // R mod m is 1 in Montgomery form
    }
    mont(a, a, x, m, inv, k);
    for (size_t i = 0; i < en; i++) for (int b = 7; b >= 0; b--) { mont(r, r, r, m, inv, k); if (exp[i] >> b & 1) mont(r, r, a, m, inv, k); }
    one[0] = 1; mont(r, r, one, m, inv, k);
    for (size_t i = 0; i < mn; i++) out[mn - 1 - i] = (uint8_t)(r[i / 8] >> (8 * (i % 8)));
    return true;
}
bool ot_bigmul(const uint8_t *p, size_t pn, const uint8_t *q, size_t qn, uint8_t *out, size_t on) {
    if (on != pn + qn) return false; memset(out, 0, on);
    for (size_t i = pn; i-- > 0;) { uint32_t c = 0; for (size_t j = qn; j-- > 0;) { uint32_t x = (uint32_t)p[i] * q[j] + out[i + j + 1] + c; out[i + j + 1] = (uint8_t)x; c = x >> 8; } out[i] = (uint8_t)c; }
    return true;
}
