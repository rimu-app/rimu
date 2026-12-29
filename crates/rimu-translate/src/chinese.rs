//! Whether a Chinese text is in Traditional or Simplified script.
//!
//! The national character sets say it: GB 2312 is the set of Simplified
//! Chinese and Big5 that of Traditional Chinese, and each puts its everyday
//! characters into a first level. A character that both scripts share, such
//! as `人` or `后`, is in both sets. Two short lists name where they mislead.

use encoding_rs::{Encoding, BIG5, GBK};

/// The lead bytes of the first level of GB 2312 (3755 characters).
const GB2312_FIRST_LEVEL: std::ops::RangeInclusive<u8> = 0xB0..=0xD7;
/// The lead bytes of all characters of GB 2312.
const GB2312_CHARACTERS: std::ops::RangeInclusive<u8> = 0xB0..=0xF7;
/// The lowest trail byte of GB 2312; GBK puts what it adds below.
const GB2312_TRAIL: u8 = 0xA1;
/// The lead bytes of the first level of Big5 (5401 characters).
const BIG5_FIRST_LEVEL: std::ops::RangeInclusive<u8> = 0xA4..=0xC6;
/// The lead bytes of its second level. Hong Kong's additions, with some
/// Simplified characters, come after it and do not count.
const BIG5_SECOND_LEVEL: std::ops::RangeInclusive<u8> = 0xC9..=0xF9;

/// Simplified characters that Big5 has too, as rare ones of its second level.
/// The others of GB 2312's first level that are there, such as `椿` or `沏`,
/// are the same in both scripts.
const SIMPLIFIED_IN_BIG5: &str = "万与价优体党厂吨圣复宁岭庄异怀怜惊扰据机极构柜气洁确离种网羡肮胜苹茧蚕蜡触赶适";

/// Characters both scripts use, mostly in names, that GB 2312 lacks.
const SHARED_OUTSIDE_GB2312: &str = "佺堉塽奭巉帟惇昤晅晞枓棻沘沬洸浥湲潟濩炤焜煆玥珪珮琯璘璟璿甦瞭祇祐脩釭";

/// A script of Chinese.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Script {
    /// As written in Taiwan and Hong Kong.
    Traditional,
    /// As written in mainland China and Singapore.
    Simplified,
}

/// The two bytes of a character in a character set.
///
/// Inputs: the character and the set. Returns `None` for a character the set
/// does not have or writes in another number of bytes.
fn two_bytes(character: char, set: &'static Encoding) -> Option<[u8; 2]> {
    let mut buffer = [0u8; 4];
    let (bytes, _, is_missing) = set.encode(character.encode_utf8(&mut buffer));
    if is_missing {
        return None;
    }
    bytes.as_ref().try_into().ok()
}

/// The script a character is used in.
///
/// Input: the character. Returns `None` for one that both scripts use, a
/// rare one, and one that is not Chinese.
fn script_of(character: char) -> Option<Script> {
    if !('\u{4E00}'..='\u{9FFF}').contains(&character) {
        return None;
    }
    let gb2312 = two_bytes(character, GBK)
        .filter(|[lead, trail]| GB2312_CHARACTERS.contains(lead) && *trail >= GB2312_TRAIL)
        .map(|[lead, _]| GB2312_FIRST_LEVEL.contains(&lead));
    let big5 = two_bytes(character, BIG5)
        .filter(|[lead, _]| BIG5_FIRST_LEVEL.contains(lead) || BIG5_SECOND_LEVEL.contains(lead))
        .map(|[lead, _]| BIG5_FIRST_LEVEL.contains(&lead));
    match (gb2312, big5) {
        (None, Some(true)) if !SHARED_OUTSIDE_GB2312.contains(character) => Some(Script::Traditional),
        (Some(true), None) => Some(Script::Simplified),
        (Some(true), Some(false)) if SIMPLIFIED_IN_BIG5.contains(character) => Some(Script::Simplified),
        (Some(_) | None, Some(_) | None) => None,
    }
}

/// Whether a Chinese text is in Traditional script.
///
/// Input: a text in Chinese. Returns true when more of its characters are
/// used in Traditional script only than in Simplified script only, and false
/// for a text with as many of both or none. So a name in the other script
/// decides only in a text with fewer such characters than the name.
pub(crate) fn is_traditional(text: &str) -> bool {
    let (mut traditional, mut simplified) = (0usize, 0usize);
    for character in text.chars() {
        match script_of(character) {
            Some(Script::Traditional) => traditional += 1,
            Some(Script::Simplified) => simplified += 1,
            None => {}
        }
    }
    traditional > simplified
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_character_of_one_script_is_known() {
        let traditional =
            "說們這國來個時會對為經過還開關長門問間點電話語請謝讓應該認識設計費貨價買賣車東馬學書實現發將當從動務員\
臺灣審掃檔補協裡麼嗎愛辦圖團園壓夠寫屬師幣張龍閣屆滿歲體驗館飛風顧類題須難鐘錯郵選遞達運輸軟貴變調詳詢試許記";
        let simplified =
            "说们这国来个时会对为经过还开关长门问间点电话语请谢让应该认识设计费货价买卖车东马学书实现发将当从动务员\
审扫档补协吗爱办图团园压够写属师币张龙阁届满岁体验馆飞风顾类题须难错邮选递达运输软贵变调详询试许记";
        for character in traditional.chars() {
            assert_eq!(script_of(character), Some(Script::Traditional), "{character}");
        }
        for character in simplified.chars() {
            assert_eq!(script_of(character), Some(Script::Simplified), "{character}");
        }
    }

    #[test]
    fn every_listed_character_is_where_its_list_is_for() {
        for character in SIMPLIFIED_IN_BIG5.chars() {
            assert_eq!(script_of(character), Some(Script::Simplified), "{character}");
            let lead = two_bytes(character, BIG5).map(|[lead, _]| lead);
            assert!(lead.is_some_and(|lead| BIG5_SECOND_LEVEL.contains(&lead)), "{character} needs no entry");
        }
        for character in SHARED_OUTSIDE_GB2312.chars() {
            let [lead, _] = two_bytes(character, BIG5).unwrap();
            assert!(BIG5_FIRST_LEVEL.contains(&lead), "{character} needs no entry");
            let is_gb2312 = two_bytes(character, GBK)
                .is_some_and(|[lead, trail]| GB2312_CHARACTERS.contains(&lead) && trail >= GB2312_TRAIL);
            assert!(!is_gb2312, "{character} needs no entry");
        }
    }

    #[test]
    fn a_character_of_both_scripts_or_none_tells_nothing() {
        for character in "人你我的在有好明天下午后後里台面只椿沏涂栖玥璟瞭a1、。あア한".chars()
        {
            assert_eq!(script_of(character), None, "{character}");
        }
    }

    #[test]
    fn a_text_without_a_telling_character_is_not_traditional() {
        for text in ["", "Hello", "你好，明天下午三一起去吃吧。"] {
            assert!(!is_traditional(text), "{text}");
        }
    }
}
