// Opens damaged copies of real files; anything but a clean error or clean audio is a bug.
#include "../../Overtone/Engine/ot.h"
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>
#include <random>
#include <fstream>
#include <iterator>
#include <unistd.h>
#include <chrono>
int main(int argc, char **argv) {
    ot_global_init(); if (getenv("OT_SF")) ot_set_soundfont(getenv("OT_SF")); std::mt19937 r(atoi(argv[1])); int rounds = atoi(argv[2]); int opened = 0, total = 0;
    for (int f = 3; f < argc; f++) {
        std::string p = argv[f], x = p.substr(p.rfind('.') + 1); std::ifstream in(p, std::ios::binary); std::vector<char> d((std::istreambuf_iterator<char>(in)), {}); if (d.empty()) continue; if (d.size() > 3000000) d.resize(3000000);
        for (int k = 0; k < rounds; k++) {
            auto m = d; int how = r() % 4; if (how == 0) m.resize(1 + r() % m.size()); int n = how == 1 ? 1 + r() % 8 : how == 2 ? 200 : 20; size_t span = how == 3 ? std::min<size_t>(m.size(), 4096) : m.size(); for (int i = 0; i < n; i++) m[r() % std::min(span, m.size())] = (char)r();
            std::string t = "/tmp/fuzz_" + std::string(argv[1]) + "." + x; { std::ofstream o(t, std::ios::binary); o.write(m.data(), m.size()); } { std::ofstream o("/tmp/fuzz_last_" + std::string(argv[1])); o << p << " round " << k; }
            auto t0 = std::chrono::steady_clock::now(); char e[200]; total++; OTInfo inf; ot_probe(t.c_str(), nullptr, x.c_str(), 0, &inf, nullptr, nullptr, nullptr, nullptr, e, 200);
            for (int raw = 0; raw < 2; raw++) if (auto o = ot_open(t.c_str(), nullptr, x.c_str(), 0, raw, e, 200)) { opened++; ot_get_info(o, &inf); if (inf.channels < 1 || inf.channels > 256 || inf.sample_rate < 1) { printf("bad info %s\n", p.c_str()); return 1; } std::vector<float> b((size_t)4096 * inf.channels); std::vector<uint8_t> q((size_t)4096 * inf.channels); bool dsd = raw && inf.is_dsd; for (int i = 0; i < 30; i++) if ((dsd ? ot_read_dsd(o, q.data(), 4096) : ot_read(o, b.data(), 4096)) <= 0) break; ot_seek(o, inf.duration / 2); if (dsd) ot_read_dsd(o, q.data(), 4096); else ot_read(o, b.data(), 4096); ot_seek(o, 0); if (!dsd) ot_read(o, b.data(), 4096); ot_close(o); }
            OTTagEdit ed[] = {{"title", "x"}}; ot_write_tags(t.c_str(), ed, 1, nullptr, 0, nullptr, false);
            double s = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count(); if (s > 6) printf("slow %.1f s: %s round %d\n", s, p.c_str(), k);
        }
    }
    printf("fuzz: %d damaged files, %d still opened, no crash\n", total, opened);
}
