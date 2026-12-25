#!/bin/bash
# usage: Native/net/build.sh <iphoneos|iphonesimulator>  -> Native/netout/<sdk>/{lib,include}: SMB (libsmb2) and SFTP (libssh2 on OpenSSL's libcrypto)
set -euo pipefail
cd "$(dirname "$0")/.."; T=$1; OUT=$PWD/netout/$T; S=$PWD/.netsrc; J=$(getconf _NPROCESSORS_ONLN); MIN=26.0
get() { [ -d "$S/$1" ] || git -c advice.detachedHead=false clone -q --depth 1 -b "$3" "https://github.com/$2" "$S/$1"; }
mkdir -p "$S" "$OUT/lib" "$OUT/include"
get smb2 sahlberg/libsmb2 v6.0.0; get ssh2 libssh2/libssh2 libssh2-1.11.1; get ossl openssl/openssl openssl-3.5.10
SDK=$(xcrun --sdk "$T" --show-sdk-path); [ "$T" = iphoneos ] && V=-miphoneos-version-min=$MIN TARGET=ios64-xcrun || { V=-mios-simulator-version-min=$MIN; TARGET=iossimulator-arm64-xcrun; }
B=$OUT/b; rm -rf "$B"; mkdir -p "$B/ossl"
( cd "$B/ossl"; "$S/ossl/Configure" $TARGET no-shared no-tests no-apps no-docs no-engine no-legacy no-cmp no-cms no-ct no-ocsp no-ts no-srp no-psk no-comp no-dso no-quic no-ssl3 no-tls no-dtls no-ui-console no-argon2 no-ml-kem no-ml-dsa no-slh-dsa no-camellia no-aria no-seed no-idea no-rc2 no-rc4 no-sm2 no-sm3 no-sm4 no-whirlpool --prefix="$B/i" --libdir=lib "$V" -Os -fvisibility=hidden && make -s -j"$J" build_generated && make -s -j"$J" libcrypto.a ) > "$OUT/ossl.log" 2>&1 || { tail -40 "$OUT/ossl.log"; exit 1; }
mkdir -p "$B/i/include" "$B/i/lib"; cp -R "$S/ossl/include/openssl" "$B/i/include/"; cp -R "$B/ossl/include/openssl" "$B/i/include/"; cp "$B/ossl/libcrypto.a" "$B/i/lib/"
C="-DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=$T -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=$MIN -DCMAKE_BUILD_TYPE=MinSizeRel -DBUILD_SHARED_LIBS=OFF -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY"
# libssh2 needs nothing but its sources and these switches
SRC=$(sed -n '/^CSOURCES/,/[^\\]$/p' "$S/ssh2/src/Makefile.inc" | grep -oE '[a-z0-9_-]+\.c' | sort -u)
mkdir -p "$B/ssh2"; CC="xcrun --sdk $T clang -arch arm64 -isysroot $SDK $V -Os -w -fvisibility=hidden"
D="-DLIBSSH2_OPENSSL -DHAVE_UNISTD_H -DHAVE_INTTYPES_H -DHAVE_SYS_SELECT_H -DHAVE_SYS_UIO_H -DHAVE_SYS_SOCKET_H -DHAVE_SYS_IOCTL_H -DHAVE_SYS_TIME_H -DHAVE_SYS_UN_H -DHAVE_SYS_PARAM_H -DHAVE_ARPA_INET_H -DHAVE_NETINET_IN_H -DHAVE_GETTIMEOFDAY -DHAVE_STRTOLL -DHAVE_SNPRINTF -DHAVE_POLL -DHAVE_SELECT -DHAVE_O_NONBLOCK"
for f in $SRC; do $CC $D -I"$S/ssh2/include" -I"$S/ssh2/src" -I"$B/i/include" -c "$S/ssh2/src/$f" -o "$B/ssh2/${f%.c}.o" || { echo "ssh2 $f"; exit 1; }; done
xcrun --sdk "$T" libtool -static -no_warning_for_no_symbols -o "$OUT/lib/libssh2.a" "$B"/ssh2/*.o
cmake -S "$S/smb2" -B "$B/smb2" $C -DENABLE_EXAMPLES=OFF -DENABLE_LIBKRB5=OFF -DENABLE_GSSAPI=OFF -DCMAKE_C_FLAGS="-w -fvisibility=hidden" > "$OUT/smb2.log" 2>&1 && cmake --build "$B/smb2" --target smb2 -j"$J" >> "$OUT/smb2.log" 2>&1 || { tail -40 "$OUT/smb2.log"; exit 1; }
cp "$(find "$B/smb2" -name libsmb2.a | head -1)" "$OUT/lib/"; cp "$B/i/lib/libcrypto.a" "$OUT/lib/libotcrypto.a"
cp "$S"/ssh2/include/*.h "$OUT/include/"; mkdir -p "$OUT/include/smb2"; cp "$S"/smb2/include/smb2/*.h "$OUT/include/smb2/"
rm -rf "$B" "$OUT"/*.log; du -sh "$OUT/lib"
