// Writes tags through TagLib so each container keeps its native tag format.
#include "ot.h"
#include <taglib/fileref.h>
#include <taglib/tpropertymap.h>
#include <taglib/tvariant.h>
#include <taglib/tfilestream.h>
#include <taglib/apetag.h>
#include <taglib/apefooter.h>
#include <taglib/asffile.h>
#include <map>
#include <functional>
#include <vector>
#include <cstring>
#include <cstdio>
#include <unistd.h>
#include <string>
#include <algorithm>
namespace {
using namespace TagLib;
std::string extOf(const char *p) { std::string s = p; auto k = s.rfind('.'); s = k == std::string::npos ? "" : s.substr(k + 1); std::transform(s.begin(), s.end(), s.begin(), ::tolower); return s; }
struct RawFile : File { RawFile(const char *p) : File(p) {} Tag *tag() const override { return nullptr; } AudioProperties *audioProperties() const override { return nullptr; } bool save() override { return false; } };
// APEv2 block at the end of the file (TAK, OptimFROG, and TTA written by other tools)
bool writeApe(const char *path, const std::function<void(APE::Tag &)> &edit, bool must) {
    std::string image; long keep = 0;
    {
        RawFile f(path); if (!f.isOpen() || f.readOnly()) return false; long len = (long)f.length(), v1 = 0;
        if (len >= 128) { f.seek(len - 128); if (f.readBlock(3) == ByteVector("TAG", 3)) v1 = 128; }
        long foot = len - v1 - 32; bool has = false; if (foot >= 0) { f.seek(foot); has = f.readBlock(8) == ByteVector("APETAGEX", 8); }
        if (!has && !must) return false;
        APE::Tag t; if (has) { APE::Tag old(&f, foot); for (auto &i : old.itemListMap()) t.setItem(i.first, i.second); keep = foot + 32 - (long)old.footer()->completeTagSize(); } else keep = len - v1;
        edit(t); ByteVector b = t.render(); image.assign(b.data(), b.size());
    }
    FILE *o = fopen(path, "r+b"); if (!o) return false; bool ok = fseeko(o, keep, SEEK_SET) == 0 && fwrite(image.data(), 1, image.size(), o) == image.size(); fflush(o); ok = ok && ftruncate(fileno(o), keep + (long)image.size()) == 0; fclose(o); return ok;
}
// AIFF text chunks shadow the ID3 block in some players: neutralise them once tags are written
void retireAiffText(const char *path) {
    FILE *f = fopen(path, "r+b"); if (!f) return; unsigned char h[12]; if (fread(h, 1, 12, f) == 12 && !memcmp(h, "FORM", 4)) { long at = 12; while (fseek(f, at, SEEK_SET) == 0 && fread(h, 1, 8, f) == 8) { unsigned n = (unsigned)h[4] << 24 | h[5] << 16 | h[6] << 8 | h[7]; if (!memcmp(h, "NAME", 4) || !memcmp(h, "AUTH", 4) || !memcmp(h, "ANNO", 4)) { fseek(f, at, SEEK_SET); fwrite("junk", 1, 4, f); } at += 8 + (long)n + (n & 1); } } fclose(f);
}
}
extern "C" bool ot_write_tags(const char *path, const OTTagEdit *edits, int count, const uint8_t *cover, int len, const char *mime, bool removeCover) {
    using namespace TagLib;
    static const std::map<std::string, const char *> K{{"title", "TITLE"}, {"artist", "ARTIST"}, {"album", "ALBUM"}, {"album_artist", "ALBUMARTIST"}, {"composer", "COMPOSER"}, {"genre", "GENRE"}, {"date", "DATE"}, {"track", "TRACKNUMBER"}, {"disc", "DISCNUMBER"}, {"comment", "COMMENT"}, {"lyrics", "LYRICS"}, {"conductor", "CONDUCTOR"}, {"lyricist", "LYRICIST"}, {"copyright", "COPYRIGHT"}, {"isrc", "ISRC"}, {"bpm", "BPM"}, {"compilation", "COMPILATION"}, {"work", "WORK"}, {"movement", "MOVEMENTNAME"}, {"replaygain_track_gain", "REPLAYGAIN_TRACK_GAIN"}, {"replaygain_track_peak", "REPLAYGAIN_TRACK_PEAK"}, {"replaygain_album_gain", "REPLAYGAIN_ALBUM_GAIN"}, {"replaygain_album_peak", "REPLAYGAIN_ALBUM_PEAK"}};
    auto applyTo = [&](PropertyMap &p) { for (int i = 0; i < count; i++) {
        std::string k = edits[i].key, low = k; std::transform(low.begin(), low.end(), low.begin(), ::tolower); auto it = K.find(low); std::string up = k; std::transform(up.begin(), up.end(), up.begin(), ::toupper);
        String key(it != K.end() ? it->second : up.c_str(), String::UTF8);
        if (edits[i].value && *edits[i].value) p.replace(key, StringList(String(edits[i].value, String::UTF8))); else p.erase(key);
    } };
    std::string x = extOf(path); bool png = mime && strstr(mime, "png"); bool apeLike = x == "ape" || x == "wv" || x == "mpc" || x == "tak" || x == "tta" || x == "ofr" || x == "mac";
    String picName(apeLike ? (png ? "cover.png" : "cover.jpg") : "", String::UTF8);
    List<VariantMap> pic{{{"data", ByteVector((const char *)cover, cover ? (unsigned)len : 0)}, {"pictureType", "Front Cover"}, {"mimeType", mime ? mime : "image/jpeg"}, {"description", picName}}};
    if (x == "tak" || x == "ofr" || x == "ofs" || x == "tta") {
        bool ok = writeApe(path, [&](APE::Tag &t) { PropertyMap p = t.properties(); applyTo(p); t.setProperties(p); if (removeCover) t.setComplexProperties("PICTURE", {}); else if (cover && len > 0) t.setComplexProperties("PICTURE", pic); }, x != "tta");
        if (ok || x != "tta") return ok;
    }
    FileRef f(path, false); if (f.isNull()) return false;
    PropertyMap p = f.properties(); applyTo(p); f.setProperties(p);
    if (auto a = dynamic_cast<ASF::File *>(f.file())) if (a->tag()) for (int i = 0; i < count; i++) { std::string low = edits[i].key; std::transform(low.begin(), low.end(), low.begin(), ::tolower); a->tag()->attributeListMap().erase(String(low, String::UTF8)); if (!edits[i].value || !*edits[i].value) { if (low == "artist") { a->tag()->setArtist(String()); a->tag()->attributeListMap().erase("Author"); } if (low == "title") a->tag()->setTitle(String()); if (low == "comment") a->tag()->setComment(String()); } }
    if (removeCover) f.setComplexProperties("PICTURE", {}); else if (cover && len > 0) f.setComplexProperties("PICTURE", pic);
    bool ok = f.save(); if (ok && (x == "aif" || x == "aiff" || x == "aifc")) retireAiffText(path);
    return ok;
}

// used where FFmpeg does not surface the tag block (DFF)
void ot_taglib_read(const char *path, std::vector<std::pair<std::string, std::string>> &out, std::vector<uint8_t> &cover) {
    FileRef f(path, false); if (f.isNull()) return;
    static const std::map<std::string, const char *> back{{"ALBUMARTIST", "album_artist"}, {"TRACKNUMBER", "track"}, {"DISCNUMBER", "disc"}};
    for (auto &i : f.properties()) { std::string k = i.first.to8Bit(true); auto b = back.find(k); if (b != back.end()) k = b->second; else std::transform(k.begin(), k.end(), k.begin(), ::tolower); out.push_back({k, i.second.toString("; ").to8Bit(true)}); }
    for (auto &p : f.complexProperties("PICTURE")) { auto d = p["data"].toByteVector(); if (!d.isEmpty()) { cover.assign(d.begin(), d.end()); break; } }
}
