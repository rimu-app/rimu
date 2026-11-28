//! A set of [`DocId`]s stored as a bitset.

use crate::DocId;

/// Bits per storage word.
const WORD_BITS: u64 = 64;

/// A set of message ids.
///
/// The store keeps one per mailbox and per flag, and hands the intersection
/// to the search engines as an allow-list. Because ids are dense, a million
/// messages take 125 KB.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct DocSet {
    /// Bit `id % 64` of word `id / 64` is set when `id` is a member.
    words: Vec<u64>,
}

impl DocSet {
    /// Create an empty set.
    pub fn new() -> Self {
        Self::default()
    }

    /// Add `id` to the set.
    ///
    /// Returns true if it was not already present.
    pub fn insert(&mut self, id: DocId) -> bool {
        let (word, mask) = Self::locate(id);
        if word >= self.words.len() {
            self.words.resize(word + 1, 0);
        }
        let fresh = self.words[word] & mask == 0;
        self.words[word] |= mask;
        fresh
    }

    /// Remove `id` from the set.
    ///
    /// Returns true if it was present.
    pub fn remove(&mut self, id: DocId) -> bool {
        let (word, mask) = Self::locate(id);
        match self.words.get_mut(word) {
            Some(w) if *w & mask != 0 => {
                *w &= !mask;
                true
            }
            Some(_) | None => false,
        }
    }

    /// Whether `id` is a member.
    pub fn contains(&self, id: DocId) -> bool {
        let (word, mask) = Self::locate(id);
        self.words.get(word).is_some_and(|w| w & mask != 0)
    }

    /// Number of members.
    pub fn len(&self) -> usize {
        self.words.iter().map(|w| w.count_ones() as usize).sum()
    }

    /// Whether the set has no members.
    pub fn is_empty(&self) -> bool {
        self.words.iter().all(|w| *w == 0)
    }

    /// Keep only the ids that are also in `other`.
    pub fn intersect_with(&mut self, other: &DocSet) {
        self.words.truncate(other.words.len());
        for (w, o) in self.words.iter_mut().zip(&other.words) {
            *w &= o;
        }
    }

    /// Add every id of `other`.
    pub fn union_with(&mut self, other: &DocSet) {
        if other.words.len() > self.words.len() {
            self.words.resize(other.words.len(), 0);
        }
        for (w, o) in self.words.iter_mut().zip(&other.words) {
            *w |= o;
        }
    }

    /// Remove every id of `other`.
    pub fn subtract(&mut self, other: &DocSet) {
        for (w, o) in self.words.iter_mut().zip(&other.words) {
            *w &= !o;
        }
    }

    /// Iterate over the members in ascending order.
    pub fn iter(&self) -> impl Iterator<Item = DocId> + '_ {
        self.words.iter().enumerate().flat_map(|(i, &word)| {
            let base = i as u64 * WORD_BITS;
            let mut rest = word;
            std::iter::from_fn(move || {
                if rest == 0 {
                    return None;
                }
                let bit = rest.trailing_zeros() as u64;
                rest &= rest - 1;
                Some(base + bit)
            })
        })
    }

    /// Split `id` into its word index and bit mask.
    fn locate(id: DocId) -> (usize, u64) {
        ((id / WORD_BITS) as usize, 1u64 << (id % WORD_BITS))
    }
}

impl FromIterator<DocId> for DocSet {
    /// Build a set from ids, ignoring duplicates.
    fn from_iter<I: IntoIterator<Item = DocId>>(ids: I) -> Self {
        let mut set = DocSet::new();
        for id in ids {
            set.insert(id);
        }
        set
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn insert_remove_contains() {
        let mut s = DocSet::new();
        assert!(s.is_empty());
        assert!(s.insert(3));
        assert!(!s.insert(3));
        assert!(s.insert(200));
        assert!(s.contains(3) && s.contains(200));
        assert!(!s.contains(4) && !s.contains(10_000));
        assert_eq!(s.len(), 2);
        assert!(s.remove(3));
        assert!(!s.remove(3));
        assert!(!s.remove(10_000));
        assert_eq!(s.iter().collect::<Vec<_>>(), vec![200]);
    }

    #[test]
    fn set_algebra() {
        let a: DocSet = [1, 2, 64, 65, 500].into_iter().collect();
        let b: DocSet = [2, 65, 66].into_iter().collect();

        let mut and = a.clone();
        and.intersect_with(&b);
        assert_eq!(and.iter().collect::<Vec<_>>(), vec![2, 65]);

        let mut or = b.clone();
        or.union_with(&a);
        assert_eq!(or.iter().collect::<Vec<_>>(), vec![1, 2, 64, 65, 66, 500]);

        let mut diff = a.clone();
        diff.subtract(&b);
        assert_eq!(diff.iter().collect::<Vec<_>>(), vec![1, 64, 500]);
    }

    #[test]
    fn iter_is_sorted_across_words() {
        let s: DocSet = [130, 0, 63, 64, 129].into_iter().collect();
        assert_eq!(s.iter().collect::<Vec<_>>(), vec![0, 63, 64, 129, 130]);
    }
}
