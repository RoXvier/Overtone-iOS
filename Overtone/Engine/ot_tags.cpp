// Writes tags through TagLib so each container keeps its native tag format.
#include "ot.h"
#include <taglib/fileref.h>
#include <taglib/tpropertymap.h>
#include <taglib/tvariant.h>
#include <map>
#include <string>
#include <algorithm>
extern "C" bool ot_write_tags(const char *path, const OTTagEdit *edits, int count, const uint8_t *cover, int len, const char *mime, bool removeCover) {
    using namespace TagLib;
    static const std::map<std::string, const char *> K{{"title", "TITLE"}, {"artist", "ARTIST"}, {"album", "ALBUM"}, {"album_artist", "ALBUMARTIST"}, {"composer", "COMPOSER"}, {"genre", "GENRE"}, {"date", "DATE"}, {"track", "TRACKNUMBER"}, {"disc", "DISCNUMBER"}, {"comment", "COMMENT"}, {"lyrics", "LYRICS"}, {"conductor", "CONDUCTOR"}, {"lyricist", "LYRICIST"}, {"copyright", "COPYRIGHT"}, {"isrc", "ISRC"}, {"bpm", "BPM"}, {"compilation", "COMPILATION"}, {"work", "WORK"}, {"movement", "MOVEMENTNAME"}, {"replaygain_track_gain", "REPLAYGAIN_TRACK_GAIN"}, {"replaygain_track_peak", "REPLAYGAIN_TRACK_PEAK"}, {"replaygain_album_gain", "REPLAYGAIN_ALBUM_GAIN"}, {"replaygain_album_peak", "REPLAYGAIN_ALBUM_PEAK"}};
    FileRef f(path, false); if (f.isNull()) return false;
    PropertyMap p = f.properties();
    for (int i = 0; i < count; i++) {
        std::string k = edits[i].key, low = k; std::transform(low.begin(), low.end(), low.begin(), ::tolower); auto it = K.find(low); std::string up = k; std::transform(up.begin(), up.end(), up.begin(), ::toupper);
        String key(it != K.end() ? it->second : up.c_str(), String::UTF8);
        if (edits[i].value && *edits[i].value) p.replace(key, StringList(String(edits[i].value, String::UTF8))); else p.erase(key);
    }
    f.setProperties(p);
    if (removeCover) f.setComplexProperties("PICTURE", {});
    else if (cover && len > 0) f.setComplexProperties("PICTURE", {{{"data", ByteVector((const char *)cover, (unsigned)len)}, {"pictureType", "Front Cover"}, {"mimeType", mime ? mime : "image/jpeg"}, {"description", ""}}});
    return f.save();
}
