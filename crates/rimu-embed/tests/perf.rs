//! Ignored performance checks (run with `cargo test -p rimu-embed --release -- --ignored --nocapture`).

use std::time::Instant;

use rimu_embed::{Embedder, FastEmbedOptions, FastEmbedder, VectorStore};

/// Search latency over 1M random 384-d vectors.
#[test]
#[ignore]
fn search_1m_vectors() {
    const DIM: usize = 384;
    const N: u64 = 1_000_000;
    let dir = tempfile::tempdir().unwrap();
    let mut s = VectorStore::open(dir.path(), "bench", DIM).unwrap();
    let mut x: u64 = 88172645463325252;
    let mut next = move || {
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        (x >> 40) as f32 / (1u64 << 24) as f32 - 0.5
    };
    let t = Instant::now();
    for d in 0..N {
        let v: Vec<f32> = (0..DIM).map(|_| next()).collect();
        s.upsert(d, &[v]).unwrap();
        if d % 50_000 == 49_999 {
            s.flush().unwrap();
        }
    }
    s.flush().unwrap();
    println!("insert+flush {N} vectors: {:?}", t.elapsed());
    let t = Instant::now();
    let s = VectorStore::open(dir.path(), "bench", DIM).unwrap();
    println!("reopen (replay) {N} vectors: {:?}", t.elapsed());
    let q: Vec<f32> = (0..DIM).map(|_| next()).collect();
    let _ = s.search(&q, 10, None);
    let mut times = Vec::new();
    for _ in 0..10 {
        let t = Instant::now();
        let r = s.search(&q, 10, None);
        times.push(t.elapsed());
        assert_eq!(r.len(), 10);
    }
    times.sort();
    println!("search top-10 over {N}x{DIM}: median {:?}, min {:?}, max {:?}", times[5], times[0], times[9]);
}

/// Realistic mixed English/Russian passages.
fn passages(n: usize) -> Vec<String> {
    let en = [
        "Hi team, attaching the Q3 budget spreadsheet. Please review the marketing line items before Friday's meeting and send me your comments. We need to finalize numbers with finance by the end of next week.",
        "Your invoice #48213 for March is now available. The total amount due is 1,240.00 USD and payment is expected within 30 days. Contact billing if you have any questions about the charges.",
        "Reminder: the quarterly security training is mandatory for all employees. Complete the course in the learning portal and acknowledge the updated acceptable use policy.",
        "Thanks for your flight booking. Your itinerary from Amsterdam to Tbilisi departs on Tuesday at 07:45. Check in online 24 hours before departure and remember your passport.",
    ];
    let ru = [
        "Добрый день, коллеги! Направляю во вложении отчёт за третий квартал. Прошу ознакомиться с разделом по расходам и прислать замечания до пятницы, чтобы мы успели согласовать цифры с финансовым отделом.",
        "Ваш счёт №48213 за март сформирован. Сумма к оплате составляет 98 500 рублей, оплатить необходимо в течение тридцати дней. По вопросам начислений обращайтесь в бухгалтерию.",
        "Напоминаем, что прохождение ежегодного обучения по информационной безопасности обязательно для всех сотрудников. Пройдите курс на портале и подтвердите ознакомление с политикой.",
        "Спасибо за бронирование билета. Ваш рейс из Москвы в Тбилиси вылетает во вторник в 07:45. Пройдите онлайн-регистрацию за сутки до вылета и не забудьте паспорт.",
    ];
    (0..n)
        .map(|i| {
            let (a, b) = if i % 2 == 0 { (&en, &ru) } else { (&ru, &en) };
            format!("{} {} #{i}", a[i % 4], b[(i / 4) % 4])
        })
        .collect()
}

/// FastEmbedder throughput on 512 passages (downloads the model on first run).
#[test]
#[ignore]
fn embed_throughput() {
    let cache = std::env::var("RIMU_EMBED_CACHE").unwrap_or_else(|_| "/tmp/rimu-embed-cache".into());
    let e = FastEmbedder::with_options(
        std::path::Path::new(&cache),
        FastEmbedOptions {
            batch_size: std::env::var("RIMU_EMBED_BATCH").ok().and_then(|v| v.parse().ok()).unwrap_or(32),
            threads: std::env::var("RIMU_EMBED_THREADS").ok().and_then(|v| v.parse().ok()),
            ..FastEmbedOptions::default()
        },
    )
    .unwrap();
    let p = passages(512);
    let _ = e.embed_passages(&p[..8]).unwrap(); // warm up
    let t = Instant::now();
    let v = e.embed_passages(&p).unwrap();
    let dt = t.elapsed();
    assert_eq!(v.len(), 512);
    assert_eq!(v[0].len(), e.dim());
    println!("embedded 512 passages in {dt:?}: {:.1} passages/sec", 512.0 / dt.as_secs_f64());
    let q = e.embed_query("счёт за март").unwrap();
    let dots: Vec<f32> = v.iter().map(|x| x.iter().zip(&q).map(|(a, b)| a * b).sum()).collect();
    println!(
        "sample query-passage cosine range: {:?}",
        (dots.iter().cloned().fold(1.0, f32::min), dots.iter().cloned().fold(-1.0, f32::max))
    );
}
