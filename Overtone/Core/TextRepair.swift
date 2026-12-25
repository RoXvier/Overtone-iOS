import Foundation

/// Tags are often stored in a legacy code page and read back as garbage. This turns the bytes into the text they were meant to be.
enum TextRepair {
    static let choices: [(id: String, name: String)] = [("utf-8", "UTF-8"), ("gb18030", "GB18030"), ("big5", "Big5"), ("shift_jis", "Shift-JIS"), ("euc-kr", "EUC-KR"), ("windows-1251", "Windows-1251"), ("windows-1252", "Windows-1252")]

    static func encoding(_ id: String) -> String.Encoding {
        func cf(_ e: CFStringEncodings) -> String.Encoding { .init(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(e.rawValue))) }
        switch id {
        case "gb18030": return cf(.GB_18030_2000)
        case "big5": return cf(.big5_HKSCS_1999)
        case "shift_jis": return .shiftJIS
        case "euc-kr": return cf(.dosKorean)
        case "windows-1251": return .windowsCP1251
        case "windows-1252": return .windowsCP1252
        default: return .utf8
        }
    }

    /// The original bytes behind a value, or nil when it is ordinary Unicode text that needs no help.
    static func legacyBytes(_ d: Data) -> Data? {
        guard d.contains(where: { $0 >= 0x80 }) else { return nil }
        guard let s = String(data: d, encoding: .utf8) else { return d }
        var out = Data(); out.reserveCapacity(s.count)
        for u in s.unicodeScalars {
            if u.value < 0x100 { out.append(UInt8(u.value)) }
            else if let b = cp1252[u.value] { out.append(b) }
            else { return nil }
        }
        return out
    }
    private static let cp1252: [UInt32: UInt8] = [0x20AC: 0x80, 0x201A: 0x82, 0x0192: 0x83, 0x201E: 0x84, 0x2026: 0x85, 0x2020: 0x86, 0x2021: 0x87, 0x02C6: 0x88, 0x2030: 0x89, 0x0160: 0x8A, 0x2039: 0x8B, 0x0152: 0x8C, 0x017D: 0x8E, 0x2018: 0x91, 0x2019: 0x92, 0x201C: 0x93, 0x201D: 0x94, 0x2022: 0x95, 0x2013: 0x96, 0x2014: 0x97, 0x02DC: 0x98, 0x2122: 0x99, 0x0161: 0x9A, 0x203A: 0x9B, 0x0153: 0x9C, 0x017E: 0x9E, 0x0178: 0x9F]

    static func decode(_ d: Data, as id: String) -> String? {
        if id == "utf-8" { return String(data: d, encoding: .utf8) }
        return String(data: d, encoding: encoding(id))
    }

    /// Picks the code page for a whole file by looking at all of its values together.
    static func detect(_ values: [Data]) -> String? {
        let bytes = values.compactMap(legacyBytes)
        guard !bytes.isEmpty else { return nil }
        let joined = bytes.reduce(into: Data()) { $0.append($1); $0.append(0x0A) }
        // UTF-8 bytes that were read as Latin-1
        if String(data: joined, encoding: .utf8) != nil { return "utf-8" }
        let high = joined.filter { $0 >= 0x80 }.count
        var best: (String, Double)? = nil
        for id in ["gb18030", "big5", "shift_jis", "euc-kr", "windows-1251", "windows-1252"] {
            guard let s = decode(joined, as: id) else { continue }
            let v = score(s, id: id, high: high, bytes: joined)
            if best == nil || v > best!.1 { best = (id, v) }
        }
        return best?.0
    }

    private static func score(_ s: String, id: String, high: Int, bytes: Data) -> Double {
        var total = 0.0, n = 0.0
        for u in s.unicodeScalars where u.value >= 0x80 {
            n += 1; let v = u.value
            switch v {
            case 0x3040...0x30FF: total += id == "shift_jis" ? 1.6 : 0.2
            case 0xAC00...0xD7A3: total += id == "euc-kr" ? 1.4 : 0.1
            case 0x4E00...0x9FFF: total += TextRepair.common.contains(u) ? 1.5 : 0.35
            case 0x3000...0x303F, 0xFF01...0xFF5E: total += 0.8
            case 0xFF61...0xFF9F: total -= 0.8                         // half-width kana: nearly always a wrong guess
            case 0xE000...0xF8FF, 0xFFFD, 0x80...0x9F: total -= 3
            case 0x0400...0x045F: total += id == "windows-1251" ? 0.95 : 0.1
            case 0xC0...0xFF: total += id == "windows-1252" ? 0.5 : 0
            case 0x3400...0x4DBF, 0x20000...0x2FFFF: total -= 0.8
            default: total += id == "windows-1252" ? 0.1 : -0.2
            }
        }
        guard n > 0 else { return 0 }
        // accented Latin letters stand alone between ASCII letters; runs of high bytes are a double-byte script
        if id == "windows-1252" || id == "windows-1251" {
            var runs = 0, inRun = false, longest = 0, cur = 0
            for b in bytes { if b >= 0x80 { cur += 1; if !inRun { runs += 1; inRun = true } } else { inRun = false; longest = max(longest, cur); cur = 0 } }
            longest = max(longest, cur)
            if id == "windows-1252" { return longest <= 2 ? 1.2 : -Double(longest) * 0.2 }
            // Cyrillic words mix case at the start only and rarely contain rare letters
            let lower = s.unicodeScalars.filter { (0x0430...0x044F).contains($0.value) }.count
            return total / n + (Double(lower) / n > 0.55 ? 0.6 : -0.9)
        }
        return total / n
    }

    /// Frequent characters in Chinese and Japanese titles, simplified and traditional.
    private static let common: Set<Unicode.Scalar> = Set("的一是不了在人有我他这這中大来來上国國个個到说說们們为為子和你地出道也时時年得就那要下以生会會自着著去之过過家学學对對可她里裡后後小么麼心多天而能好都然没沒日于於起还還发發成事只作当當想看文无無开開手十用主行方又如前所本见見经經头頭面公同三已老从從动動两兩长長知民样樣现現分将將外但身些与與高意进進把法此实實回二理美点點月明其种種声聲全工己话話儿兒者向情部正名定女问問力机機给給等几幾很业業最间間新什打便位因重被走电電四第门門相次东東政海口使教西再平真听聽世气氣信北少关關并並内內加化由却卻代军軍产產入先山五太水万萬市眼体體别別处處总總才场場师師书書比住员員九笑性通目华華报報立马馬命张張活难難神数數件安表原车車白应應路期叫死常提感金何更反合放做系计計或司利受光王果亲親界及今京务務制解各任至清物台象记記边邊共风風战戰干接它许許八特觉覺望直服毛林题題建南度统統色字请請交爱愛让讓认認算论論百吃义義科怎元社术術结結六功指思非流每青管夫连連远遠资資队隊跟带帶花快条條院变變联聯言权權往展该該领領传傳近留红紅治决決周保达達办辦运運武半候七必城父强強步完革深区區即求品士转轉量空甚众眾技轻輕程告江语語英基派满滿式李息写寫呢识識极極令黄黃德收脸臉钱錢党黨倒未持取设設始版双雙历歷越史商千片容研像找友孩站广廣改议議形委早房音火际際则則首单單据據导導影失拿网網香似斯专專石若兵弟谁誰校读讀志飞飛观觀争爭究包组組造落视視济濟喜离離虽雖坐集编編宝寶谈談府拉黑且随隨格尽盡剑劍讲講布杀殺微怕母调調局根曲准準团團段终終乐樂切级級克精官示冲沖竟乎男举舉客证證苦照注费費足尔爾招群热熱推晚响響称稱兴興待约約阳陽哥惊驚吗嗎整支古汉漢突号號绝絕选選吧参參刊亚亞复復伤傷类類备備欢歡另港势勢刻星断斷陈陳掌农農夜般念价價脑腦规規底故省妈媽刚剛句显顯消衣陆陸器确確破具居批送泪淚唱歌恋戀雨雪春夏秋冬梦夢伴奏交響樂團专輯精选作品集唱片钢琴鋼琴小提琴協協奏鸣鳴弦管弦板图圖形灰度海拔雾霧重奏桜夢恋空君僕涙風歌声".unicodeScalars)
}
