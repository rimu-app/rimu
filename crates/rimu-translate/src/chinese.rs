//! Whether a Chinese text is in Traditional or Simplified script.
//!
//! No list of characters is kept here: the national character sets say it.
//! GB 2312 is the set of Simplified Chinese and Big5 that of Traditional
//! Chinese, and each puts its everyday characters into a first level. A
//! character that both scripts share, such as `人` or `后`, is in both sets.

use encoding_rs::{Encoding, BIG5, GBK};

/// The lead bytes of the first level of GB 2312 (3755 characters).
const GB2312_FIRST_LEVEL: std::ops::RangeInclusive<u8> = 0xB0..=0xD7;
/// The lead bytes of all characters of GB 2312.
const GB2312_CHARACTERS: std::ops::RangeInclusive<u8> = 0xB0..=0xF7;
/// The lowest trail byte of GB 2312; GBK puts what it adds below.
const GB2312_TRAIL: u8 = 0xA1;
/// The lead bytes of the first level of Big5 (5401 characters).
const BIG5_FIRST_LEVEL: std::ops::RangeInclusive<u8> = 0xA4..=0xC6;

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
    let is_everyday_big5 = two_bytes(character, BIG5).is_some_and(|[lead, _]| BIG5_FIRST_LEVEL.contains(&lead));
    match (gb2312, is_everyday_big5) {
        (None, true) => Some(Script::Traditional),
        (Some(true), false) => Some(Script::Simplified),
        (Some(_), true) | (Some(false), false) | (None, false) => None,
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
    fn a_character_of_both_scripts_or_none_tells_nothing() {
        for character in "人你我的在有好明天下午后後里台面只a1、。あア한".chars() {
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
