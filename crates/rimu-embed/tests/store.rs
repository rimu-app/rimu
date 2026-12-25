//! Integration tests for [`rimu_embed::VectorStore`].

use std::collections::HashSet;
use std::fs::OpenOptions;
use std::io::Write;

use rimu_embed::VectorStore;

const DIM: usize = 16;

/// Deterministic pseudo-random vector for `seed`.
fn vec_for(seed: u64) -> Vec<f32> {
    let mut x = seed.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
    (0..DIM)
        .map(|_| {
            x = x.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
            ((x >> 33) as f32 / (1u64 << 31) as f32) - 0.5
        })
        .collect()
}

/// Insert, search, and see the exact vector as top hit with score near 1.
#[test]
fn roundtrip() {
    let dir = tempfile::tempdir().unwrap();
    let mut s = VectorStore::open(dir.path(), "m", DIM).unwrap();
    for d in 0..50u64 {
        s.upsert(d, &[vec_for(d)]).unwrap();
    }
    assert_eq!(s.len(), 50);
    assert!(s.contains(7) && !s.contains(99));
    let hits = s.search(&vec_for(7), 3, None);
    assert_eq!(hits.len(), 3);
    assert_eq!(hits[0].0, 7);
    assert!(hits[0].1 > 0.99, "{}", hits[0].1);
    assert!(hits[0].1 >= hits[1].1 && hits[1].1 >= hits[2].1);
}

/// A doc's score is the max over its chunks.
#[test]
fn multi_chunk_uses_max() {
    let dir = tempfile::tempdir().unwrap();
    let mut s = VectorStore::open(dir.path(), "m", DIM).unwrap();
    s.upsert(1, &[vec_for(100), vec_for(5), vec_for(101)]).unwrap();
    s.upsert(2, &[vec_for(6)]).unwrap();
    let hits = s.search(&vec_for(5), 2, None);
    assert_eq!(hits[0].0, 1);
    assert_eq!(hits.iter().filter(|h| h.0 == 1).count(), 1);
}

/// Data survives flush + reopen, including replacement and removal.
#[test]
fn reopen_after_flush() {
    let dir = tempfile::tempdir().unwrap();
    {
        let mut s = VectorStore::open(dir.path(), "m", DIM).unwrap();
        for d in 0..20u64 {
            s.upsert(d, &[vec_for(d)]).unwrap();
        }
        s.flush().unwrap();
        s.upsert(3, &[vec_for(1000)]).unwrap();
        s.remove(4).unwrap();
        s.flush().unwrap();
    }
    let s = VectorStore::open(dir.path(), "m", DIM).unwrap();
    assert_eq!(s.len(), 19);
    assert!(!s.contains(4));
    assert_eq!(s.search(&vec_for(1000), 1, None)[0].0, 3);
}

/// Unflushed changes are not durable.
#[test]
fn unflushed_not_persisted() {
    let dir = tempfile::tempdir().unwrap();
    {
        let mut s = VectorStore::open(dir.path(), "m", DIM).unwrap();
        s.upsert(1, &[vec_for(1)]).unwrap();
    }
    assert_eq!(VectorStore::open(dir.path(), "m", DIM).unwrap().len(), 0);
}

/// Removed docs never show up in search.
#[test]
fn remove_excludes_from_search() {
    let dir = tempfile::tempdir().unwrap();
    let mut s = VectorStore::open(dir.path(), "m", DIM).unwrap();
    s.upsert(1, &[vec_for(1)]).unwrap();
    s.upsert(2, &[vec_for(2)]).unwrap();
    s.remove(1).unwrap();
    s.remove(12345).unwrap();
    assert_eq!(s.len(), 1);
    let hits = s.search(&vec_for(1), 5, None);
    assert_eq!(hits.len(), 1);
    assert_eq!(hits[0].0, 2);
}

/// The allow-list restricts results, and unknown ids are ignored.
#[test]
fn allow_list_filters() {
    let dir = tempfile::tempdir().unwrap();
    let mut s = VectorStore::open(dir.path(), "m", DIM).unwrap();
    for d in 0..30u64 {
        s.upsert(d, &[vec_for(d)]).unwrap();
    }
    let allow: HashSet<u64> = [10, 11, 12, 9999].into_iter().collect();
    let hits = s.search(&vec_for(3), 10, Some(&allow));
    assert_eq!(hits.len(), 3);
    assert!(hits.iter().all(|h| allow.contains(&h.0)));
    assert!(s.search(&vec_for(3), 10, Some(&HashSet::new())).is_empty());
}

/// A different model id or dimension discards old data.
#[test]
fn model_mismatch_resets() {
    let dir = tempfile::tempdir().unwrap();
    {
        let mut s = VectorStore::open(dir.path(), "a", DIM).unwrap();
        s.upsert(1, &[vec_for(1)]).unwrap();
        s.flush().unwrap();
    }
    assert_eq!(VectorStore::open(dir.path(), "b", DIM).unwrap().len(), 0);
    {
        let mut s = VectorStore::open(dir.path(), "b", DIM).unwrap();
        s.upsert(1, &[vec![0.5; 8]]).unwrap_err();
    }
    {
        let mut s = VectorStore::open(dir.path(), "b", 8).unwrap();
        s.upsert(1, &[vec![0.5; 8]]).unwrap();
        s.flush().unwrap();
    }
    assert_eq!(VectorStore::open(dir.path(), "b", 8).unwrap().len(), 1);
    assert_eq!(VectorStore::open(dir.path(), "b", DIM).unwrap().len(), 0);
}

/// A torn append (partial record) is discarded; earlier data is intact and the store stays writable.
#[test]
fn crash_partial_append_is_discarded() {
    let dir = tempfile::tempdir().unwrap();
    {
        let mut s = VectorStore::open(dir.path(), "m", DIM).unwrap();
        for d in 0..10u64 {
            s.upsert(d, &[vec_for(d)]).unwrap();
        }
        s.flush().unwrap();
    }
    let seg = dir.path().join("vectors.seg");
    let mut garbage = vec![1u8];
    garbage.extend_from_slice(&77u64.to_le_bytes());
    garbage.extend_from_slice(&1u32.to_le_bytes());
    garbage.extend_from_slice(&[9u8; 10]); // truncated payload
    OpenOptions::new().append(true).open(&seg).unwrap().write_all(&garbage).unwrap();
    {
        let mut s = VectorStore::open(dir.path(), "m", DIM).unwrap();
        assert_eq!(s.len(), 10);
        assert!(!s.contains(77));
        s.upsert(11, &[vec_for(11)]).unwrap();
        s.flush().unwrap();
    }
    let s = VectorStore::open(dir.path(), "m", DIM).unwrap();
    assert_eq!(s.len(), 11);
    assert!(s.contains(11));
}

/// A flush after one that wrote only a part (a full disk) takes that part away first.
#[test]
fn a_flush_writes_over_a_failed_one() {
    let dir = tempfile::tempdir().unwrap();
    let mut s = VectorStore::open(dir.path(), "m", DIM).unwrap();
    s.upsert(1, &[vec_for(1)]).unwrap();
    s.flush().unwrap();
    let mut f = OpenOptions::new().append(true).open(dir.path().join("vectors.seg")).unwrap();
    f.write_all(&[1, 2, 3]).unwrap();
    s.upsert(2, &[vec_for(2)]).unwrap();
    s.flush().unwrap();
    let s = VectorStore::open(dir.path(), "m", DIM).unwrap();
    assert!(s.contains(1) && s.contains(2));
}

/// A leftover partial temp file (crash during compaction) is ignored and removed.
#[test]
fn crash_partial_temp_is_ignored() {
    let dir = tempfile::tempdir().unwrap();
    {
        let mut s = VectorStore::open(dir.path(), "m", DIM).unwrap();
        s.upsert(1, &[vec_for(1)]).unwrap();
        s.flush().unwrap();
    }
    let tmp = dir.path().join("vectors.seg.tmp");
    std::fs::write(&tmp, b"SHVEC\0\0\x01garbage").unwrap();
    let s = VectorStore::open(dir.path(), "m", DIM).unwrap();
    assert_eq!(s.len(), 1);
    assert!(!tmp.exists());
}

/// A corrupted byte inside a record truncates replay at that record.
#[test]
fn corrupt_record_truncates() {
    let dir = tempfile::tempdir().unwrap();
    {
        let mut s = VectorStore::open(dir.path(), "m", DIM).unwrap();
        s.upsert(1, &[vec_for(1)]).unwrap();
        s.flush().unwrap();
        s.upsert(2, &[vec_for(2)]).unwrap();
        s.flush().unwrap();
    }
    let seg = dir.path().join("vectors.seg");
    let mut b = std::fs::read(&seg).unwrap();
    let n = b.len();
    b[n - 10] ^= 0xFF;
    std::fs::write(&seg, b).unwrap();
    let s = VectorStore::open(dir.path(), "m", DIM).unwrap();
    assert_eq!(s.len(), 1);
    assert!(s.contains(1));
}

/// Heavy churn triggers compaction: the file shrinks and contents are preserved.
#[test]
fn compaction_shrinks_file() {
    let dir = tempfile::tempdir().unwrap();
    let seg = dir.path().join("vectors.seg");
    let mut s = VectorStore::open(dir.path(), "m", DIM).unwrap();
    for d in 0..100u64 {
        s.upsert(d, &[vec_for(d)]).unwrap();
    }
    s.flush().unwrap();
    let before = std::fs::metadata(&seg).unwrap().len();
    for d in 0..60u64 {
        s.remove(d).unwrap();
    }
    s.flush().unwrap();
    let after = std::fs::metadata(&seg).unwrap().len();
    assert!(after < before, "{after} !< {before}");
    assert_eq!(s.len(), 40);
    assert_eq!(s.search(&vec_for(80), 1, None)[0].0, 80);
    drop(s);
    let s = VectorStore::open(dir.path(), "m", DIM).unwrap();
    assert_eq!(s.len(), 40);
    assert_eq!(s.search(&vec_for(80), 1, None)[0].0, 80);
}

/// Bad inputs are rejected or yield nothing.
#[test]
fn edge_cases() {
    let dir = tempfile::tempdir().unwrap();
    let mut s = VectorStore::open(dir.path(), "m", DIM).unwrap();
    assert!(s.is_empty());
    assert!(s.upsert(1, &[]).is_err());
    assert!(s.search(&vec_for(1), 3, None).is_empty());
    s.upsert(1, &[vec_for(1)]).unwrap();
    assert!(s.search(&[1.0; 3], 3, None).is_empty());
    assert!(s.search(&vec_for(1), 0, None).is_empty());
    assert!(VectorStore::open(dir.path(), "m", 0).is_err());
}
