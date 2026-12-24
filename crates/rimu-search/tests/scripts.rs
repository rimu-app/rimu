//! Words of scripts written without spaces, and Russian ё.

use rimu_model::{Address, DocId, IndexAttachment, IndexDoc};
use rimu_search::{parse_query, HighlightScope, Highlighter, SearchIndex, SearchResults};

/// A message from `from` with a subject and a body.
fn msg(id: DocId, from: &str, subject: &str, body: &str) -> IndexDoc {
    IndexDoc {
        doc_id: id,
        account: "me@example.com".into(),
        date: Some(1_700_000_000 + id as i64),
        subject: subject.into(),
        from: vec![Address { name: Some(from.into()), email: Some("x@example.com".into()) }],
        to: Vec::new(),
        cc: Vec::new(),
        bcc: Vec::new(),
        size: 0,
        body: body.into(),
        attachments: Vec::new(),
    }
}

/// An index of `docs`.
fn index_of(docs: &[IndexDoc]) -> (tempfile::TempDir, SearchIndex) {
    let tmp = tempfile::tempdir().unwrap();
    let index = SearchIndex::open(&tmp.path().join("index")).unwrap();
    for doc in docs {
        index.add(doc).unwrap();
    }
    index.commit().unwrap();
    (tmp, index)
}

/// The first page of `query`.
fn search(index: &SearchIndex, query: &str) -> SearchResults {
    index.search(&parse_query(query), None, None, 50, 0).unwrap()
}

/// The ids found for `query`, sorted.
fn ids(index: &SearchIndex, query: &str) -> Vec<DocId> {
    let mut ids: Vec<DocId> = search(index, query).hits.iter().map(|hit| hit.doc_id).collect();
    ids.sort();
    ids
}

/// Chinese, Japanese, Korean and Thai mail.
fn mail() -> Vec<IndexDoc> {
    let mut with_file = msg(5, "山田", "資料", "ご確認ください。");
    with_file.attachments.push(IndexAttachment {
        filename: Some("2026年度予算案.pdf".into()),
        text: Some("来年度の広告費について".into()),
        ..IndexAttachment::default()
    });
    vec![
        msg(1, "田中太郎", "ご請求書の送付について", "先月分のサーバー利用料の請求書を2026年3月に送付いたします。"),
        msg(2, "王小明", "会议通知", "请大家明天下午三点在北京办公室参加项目会议。"),
        msg(3, "김민수", "주간회의자료", "내일 회의에서 발표할 자료를 첨부합니다."),
        msg(4, "สมชาย", "การเดินทาง", "ผมอยากไปเที่ยวเชียงใหม่ในเดือนหน้า"),
        with_file,
        msg(6, "Bob", "求人", "請負の書類と求人。12月の猫"),
    ]
}

/// A word is found inside a sentence, in every field, and only where its
/// characters stand together.
#[test]
fn words_are_found_inside_a_sentence() {
    let (_tmp, index) = index_of(&mail());
    let cases: [(&str, &[DocId]); 27] = [
        ("請求書", &[1]),
        ("請求", &[1]),
        ("サーバー", &[1]),
        ("サーバー 送付", &[1]),
        ("from:田中", &[1]),
        ("from:太郎", &[1]),
        ("subject:送付", &[1]),
        ("办公室", &[2]),
        ("北京 会议", &[2]),
        ("会议 -北京", &[]),
        ("项目会议 OR サーバー", &[1, 2]),
        ("猫", &[6]),
        ("求", &[1, 6]),
        ("회의", &[3]),
        ("회의자료", &[3]),
        ("자료 회의", &[3]),
        ("เที่ยว", &[4]),
        ("เชียงใหม่", &[4]),
        ("予算", &[5]),
        ("filename:予算案", &[5]),
        ("attachment:広告費", &[5]),
        ("書求", &[]),
        ("3月", &[1]),
        ("2月", &[]),
        ("2026年3月", &[1]),
        ("\"請求書を2026年\"", &[1]),
        ("\"請求書 2026年\"", &[]),
    ];
    for (query, expected) in cases {
        assert_eq!(ids(&index, query), expected, "{query}");
        assert!(search(&index, query).corrections.is_empty(), "{query}");
    }
}

/// The word found is highlighted as one piece wherever it stands, and its
/// parts nowhere else.
#[test]
fn the_word_found_is_highlighted_whole() {
    let (_tmp, index) = index_of(&mail());
    let found = search(&index, "請求書");
    let marked = |frags: &[rimu_search::Fragment]| -> Vec<String> {
        frags.iter().filter(|f| f.hl).map(|f| f.text.clone()).collect()
    };
    assert_eq!(marked(&found.hits[0].snippet), ["請求書"]);
    let words = found.highlight.terms(HighlightScope::Subject);
    assert_eq!(words, ["請求書"]);
    let highlighter = Highlighter::from_term_list(&words);
    assert_eq!(marked(&highlighter.mark("Re: ご請求書(請求、求書)と請求書")), ["請求書", "請求書"]);
    assert_eq!(marked(&Highlighter::from_term_list(&["3月".into(), "月に".into()]).mark("13月、3月に")), ["3月に"]);
    let thai = search(&index, "เที่ยว");
    assert_eq!(marked(&thai.hits[0].snippet), ["เที่ยว"]);
}

/// е and ё are one letter, in what is searched and in what is highlighted.
#[test]
fn yo_is_ye() {
    let (_tmp, index) = index_of(&[
        msg(1, "Пётр Королёв", "Ещё один отчёт", "Всё готово."),
        msg(2, "Петр", "Еще письмо", "Все готово."),
    ]);
    for query in ["еще", "ещё", "ЕЩЁ", "\"еще\"", "все", "всё", "from:петр", "from:Пётр"] {
        assert_eq!(ids(&index, query), [1, 2], "{query}");
    }
    assert_eq!(ids(&index, "королев отчет"), [1]);
    let found = search(&index, "отчет");
    let pieces = found.highlight.highlighter(HighlightScope::Subject).mark("Ещё один отчёт");
    assert_eq!(pieces.last().map(|f| (f.text.as_str(), f.hl)), Some(("отчёт", true)));
    assert!(search(&index, "все").hits.iter().all(|hit| hit.snippet.iter().any(|f| f.hl)));
}
