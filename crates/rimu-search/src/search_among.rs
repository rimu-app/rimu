//! Asking a search about messages that are known already.

use super::*;

impl SearchIndex {
    /// Which of some messages a search finds, without its other results.
    ///
    /// Inputs: `query`, `allow`, `groups` and `semantic` as for
    /// [`SearchIndex::search_grouped`], the order and the stale messages of
    /// the search (`opts`; its mode and page do not matter), and the messages
    /// asked about. The answer is the same as looking for them on every page
    /// of the hybrid search in that order. It takes about as long as there
    /// are messages asked about; only for one that is allowed but does not
    /// match by word are the others looked at, because whether it is found by
    /// meaning depends on them. Returns those found, or an error when a state
    /// filter in a group has no set.
    pub fn search_among(
        &self,
        query: &ParsedQuery,
        allow: Option<&DocSet>,
        groups: &GroupSets,
        semantic: Option<Semantic<'_>>,
        opts: &SearchOptions,
        ids: &[DocId],
    ) -> Result<HashSet<DocId>> {
        let reach = Reach { allow: allow.map(|a| Arc::new(a.clone())), stale: Arc::clone(&opts.stale) };
        let allowed: Vec<DocId> = ids.iter().copied().filter(|&id| reach.contains(id)).collect();
        if allowed.is_empty() {
            return Ok(HashSet::new());
        }
        let searcher = self.searcher();
        let accounts =
            if query.names_accounts() { indexed_accounts(&searcher, self.fields.account)? } else { Vec::new() };
        let expander = Expander::new(&searcher, &opts.stale);
        let groups = GroupReader {
            fields: &self.fields,
            accounts: &accounts,
            sets: groups,
            expander: &expander,
            opts: BuildOptions { prefix_last: true },
        };
        let by_word = build_lexical(query, &groups)?.map(|(q, _)| q);
        let mut found = match &by_word {
            Some(q) => self.matching_among(&searcher, &**q, &allowed, &reach)?,
            None => HashSet::new(),
        };
        let rest: HashSet<DocId> = allowed.into_iter().filter(|id| !found.contains(id)).collect();
        let semantic = semantic.filter(|(_, store)| !store.is_empty());
        if let (Some(semantic), true, false) = (semantic, query.has_text(), rest.is_empty()) {
            let word_matches = match (&by_word, found.len()) {
                (Some(q), 0) => collect(&searcher, &**q, Count, &reach)?,
                (Some(_), known) => known,
                (None, _) => 0,
            };
            if !opts.sort.lists_meaning(word_matches) {
                return Ok(found);
            }
            let close =
                self.semantic_candidates(&searcher, semantic, query, meaning_filter(query, &groups)?, &reach)?;
            found.extend(close.into_iter().map(|hit| hit.0).filter(|id| rest.contains(id)));
        }
        Ok(found)
    }
}
