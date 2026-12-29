//! Whether a Chinese text is in Traditional or Simplified script.

/// Common characters that are written differently in the two scripts, as
/// (Traditional, Simplified). Characters whose Simplified form is also a
/// Traditional character of its own (`後` and `后`) are left out.
const PAIRS: &[(char, char)] = &[
    ('說', '说'),
    ('們', '们'),
    ('這', '这'),
    ('國', '国'),
    ('來', '来'),
    ('個', '个'),
    ('時', '时'),
    ('會', '会'),
    ('對', '对'),
    ('為', '为'),
    ('經', '经'),
    ('過', '过'),
    ('還', '还'),
    ('開', '开'),
    ('關', '关'),
    ('長', '长'),
    ('門', '门'),
    ('問', '问'),
    ('間', '间'),
    ('點', '点'),
    ('電', '电'),
    ('話', '话'),
    ('語', '语'),
    ('請', '请'),
    ('謝', '谢'),
    ('讓', '让'),
    ('應', '应'),
    ('該', '该'),
    ('認', '认'),
    ('識', '识'),
    ('設', '设'),
    ('計', '计'),
    ('費', '费'),
    ('貨', '货'),
    ('價', '价'),
    ('買', '买'),
    ('賣', '卖'),
    ('車', '车'),
    ('東', '东'),
    ('馬', '马'),
    ('學', '学'),
    ('書', '书'),
    ('實', '实'),
    ('現', '现'),
    ('發', '发'),
    ('將', '将'),
    ('當', '当'),
    ('從', '从'),
    ('動', '动'),
    ('務', '务'),
    ('員', '员'),
    ('單', '单'),
    ('號', '号'),
    ('訂', '订'),
    ('證', '证'),
    ('資', '资'),
    ('訊', '讯'),
    ('網', '网'),
    ('頁', '页'),
    ('戶', '户'),
    ('銀', '银'),
    ('錢', '钱'),
    ('聯', '联'),
    ('絡', '络'),
    ('繼', '继'),
    ('續', '续'),
    ('約', '约'),
    ('級', '级'),
    ('線', '线'),
    ('維', '维'),
    ('統', '统'),
    ('編', '编'),
    ('總', '总'),
    ('結', '结'),
    ('給', '给'),
    ('業', '业'),
    ('廣', '广'),
    ('場', '场'),
    ('報', '报'),
    ('導', '导'),
    ('專', '专'),
    ('傳', '传'),
    ('備', '备'),
    ('優', '优'),
    ('條', '条'),
    ('標', '标'),
    ('樣', '样'),
    ('機', '机'),
    ('權', '权'),
    ('歡', '欢'),
    ('氣', '气'),
    ('濟', '济'),
    ('營', '营'),
    ('產', '产'),
    ('確', '确'),
    ('組', '组'),
    ('義', '义'),
    ('與', '与'),
    ('舊', '旧'),
    ('處', '处'),
    ('術', '术'),
    ('親', '亲'),
    ('觀', '观'),
    ('記', '记'),
    ('許', '许'),
    ('試', '试'),
    ('詢', '询'),
    ('詳', '详'),
    ('調', '调'),
    ('變', '变'),
    ('貴', '贵'),
    ('軟', '软'),
    ('輸', '输'),
    ('運', '运'),
    ('達', '达'),
    ('遞', '递'),
    ('選', '选'),
    ('郵', '邮'),
    ('錯', '错'),
    ('鐘', '钟'),
    ('難', '难'),
    ('須', '须'),
    ('題', '题'),
    ('類', '类'),
    ('顧', '顾'),
    ('風', '风'),
    ('飛', '飞'),
    ('館', '馆'),
    ('驗', '验'),
    ('體', '体'),
    ('歲', '岁'),
    ('滿', '满'),
    ('閣', '阁'),
    ('屆', '届'),
    ('龍', '龙'),
    ('嗎', '吗'),
    ('愛', '爱'),
    ('辦', '办'),
    ('圖', '图'),
    ('團', '团'),
    ('園', '园'),
    ('壓', '压'),
    ('夠', '够'),
    ('寫', '写'),
    ('屬', '属'),
    ('師', '师'),
    ('幣', '币'),
    ('張', '张'),
];

/// Whether a Chinese text is in Traditional script.
///
/// Input: a text in Chinese. Returns true when more of its characters are
/// written the Traditional way than the Simplified way, so a name in the
/// other script does not decide, and false for a text with neither.
pub(crate) fn is_traditional(text: &str) -> bool {
    let (mut traditional, mut simplified) = (0usize, 0usize);
    for character in text.chars() {
        if PAIRS.iter().any(|(form, _)| *form == character) {
            traditional += 1;
        } else if PAIRS.iter().any(|(_, form)| *form == character) {
            simplified += 1;
        }
    }
    traditional > simplified
}

#[cfg(test)]
mod tests {
    use std::collections::HashSet;

    use super::*;

    #[test]
    fn every_listed_character_belongs_to_one_script() {
        let mut seen = HashSet::new();
        for (traditional, simplified) in PAIRS {
            assert!(seen.insert(*traditional), "{traditional}");
            assert!(seen.insert(*simplified), "{simplified}");
        }
    }

    #[test]
    fn a_text_without_a_telling_character_is_not_traditional() {
        for text in ["", "Hello", "你好，明天下午三一起去吃吧。"] {
            assert!(!is_traditional(text), "{text}");
        }
    }
}
