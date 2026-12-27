//! The compiled engine on a real model.
//!
//! Needs the `engine` feature and a model on disk: set
//! `RIMU_BERGAMOT_TEST_MODEL` to a directory holding the unpacked Russian to
//! English files (`model.ruen.intgemm.alphas.bin`, `lex.50.50.ruen.s2t.bin`,
//! `vocab.ruen.spm`). Without the variable the tests pass without running.
#![cfg(feature = "engine")]

use std::path::PathBuf;

use rimu_bergamot::{Engine, EngineError, Markup, ModelFiles};

/// The Russian to English model named by the environment, if any.
fn russian_to_english() -> Option<ModelFiles> {
    let dir = PathBuf::from(std::env::var_os("RIMU_BERGAMOT_TEST_MODEL")?);
    Some(ModelFiles {
        model: dir.join("model.ruen.intgemm.alphas.bin"),
        shortlist: dir.join("lex.50.50.ruen.s2t.bin"),
        source_vocab: dir.join("vocab.ruen.spm"),
        target_vocab: dir.join("vocab.ruen.spm"),
    })
}

#[test]
fn translates_plain_text_and_keeps_html_tags() {
    let Some(model) = russian_to_english() else {
        return;
    };
    let engine = Engine::shared(2).expect("engine");
    let plain = engine
        .translate(std::slice::from_ref(&model), &["Привет! Как дела?", "Спасибо за письмо."], Markup::Plain)
        .expect("plain");
    assert_eq!(plain.len(), 2);
    assert!(plain[0].to_lowercase().contains("hello"), "{plain:?}");
    assert!(plain[1].to_lowercase().contains("thank"), "{plain:?}");
    let html = engine
        .translate(
            &[model],
            &["Посмотрите <b>новый отчёт</b> по <a href=\"https://x.example/q?a=1&amp;b=2\">ссылке</a> &amp; ответьте."],
            Markup::Html,
        )
        .expect("html");
    assert!(html[0].contains("<b>") && html[0].contains("</b>"), "{html:?}");
    assert!(html[0].contains("<a href=\"https://x.example/q?a=1&amp;b=2\">"), "{html:?}");
    assert!(html[0].to_lowercase().contains("report"), "{html:?}");
}

#[test]
fn a_missing_model_is_an_error_not_a_crash() {
    if russian_to_english().is_none() {
        return;
    }
    let engine = Engine::shared(2).expect("engine");
    let missing = ModelFiles {
        model: PathBuf::from("/nonexistent/model.bin"),
        shortlist: PathBuf::from("/nonexistent/lex.bin"),
        source_vocab: PathBuf::from("/nonexistent/vocab.spm"),
        target_vocab: PathBuf::from("/nonexistent/vocab.spm"),
    };
    assert!(matches!(engine.translate(&[missing], &["x"], Markup::Plain), Err(EngineError::Model(_))));
}
