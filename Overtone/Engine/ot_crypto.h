// The few primitives an encrypted cloud drive needs. Apple's CommonCrypto on iOS; OpenSSL where the tests run.
#ifndef OT_CRYPTO_H
#define OT_CRYPTO_H
#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif
bool ot_aes_ecb(const uint8_t *key16, bool encrypt, uint8_t *buf, size_t n);              // whole blocks
bool ot_aes_cbc_decrypt(const uint8_t *key16, uint8_t *buf, size_t n);                    // zero IV, whole blocks
bool ot_aes_ctr(const uint8_t *key16, const uint8_t *nonce8, int64_t offset, uint8_t *buf, size_t n); // offset: position in the file, any alignment
bool ot_pbkdf2_sha512(const char *pass, size_t pn, const uint8_t *salt, size_t sn, int rounds, uint8_t *out, size_t n);
void ot_mega_legacy_key(const uint8_t *pass, size_t n, uint8_t *key16);                   // password key of accounts made before 2018
bool ot_hashcash(const uint8_t *token48, uint32_t threshold, volatile bool *stop, uint8_t *prefix4);
bool ot_modexp(const uint8_t *base, size_t bn, const uint8_t *exp, size_t en, const uint8_t *mod, size_t mn, uint8_t *out); // big-endian, odd modulus up to 4096 bits, out has mn bytes
bool ot_bigmul(const uint8_t *p, size_t pn, const uint8_t *q, size_t qn, uint8_t *out, size_t on); // out = p·q, big-endian, on = pn + qn
#ifdef __cplusplus
}
#endif
#endif
