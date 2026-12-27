//! Asking a search about messages that are known already.

use super::*;

impl SearchIndex {
    /// Which of some messages a search finds, without its other results.
    ///
    /// Inputs: `query`, `allow`, `groups` and `semantic` as for
    /// [`SearchIndex::search_grouped`], the messages the index holds an old
    /// text of ([`SearchOptions::stale`]), and the messages asked about. The
    /// answer is the same as looking for them on every page of the hybrid
    /// search, whatever its order. It takes about as long as there are
    /// messages asked about; only for one that is allowed but does not match
    /// by word are the messages close in meaning looked up, because whether
    /// it is one of them depends on the others. Returns those found, or an
    /// error when a state filter in a group has no set.
    pub fn search_among(
        &self,
        query: &ParsedQuery,
        allow: Option<&DocSet>,
        groups: &GroupSets,
        semantic: Option<Semantic<'_>>,
        stale: &Arc<HashSet<DocId>>,
        ids: &[DocId],
    ) -> Result<HashSet<DocId>> {
        let reach = Reach { allow: allow.map(|a| Arc::new(a.clone())), stale: Arc::clone(stale) };
        let allowed: Vec<DocId> = ids.iter().copied().filter(|&id| reach.contains(id)).collect();
        if allowed.is_empty() {
            return Ok(HashSet::new());
        }
        let searcher = self.searcher();
        let accounts =
            if query.names_accounts() { indexed_accounts(&searcher, self.fields.account)? } else { Vec::new() };
        let expander = Expander::new(&searcher, stale);
        let groups = GroupReader {
            fields: &self.fields,
            accounts: &accounts,
            sets: groups,
            expander: &expander,
            opts: BuildOptions { prefix_last: true },
        };
        let mut found = match build_lexical(query, &groups)? {
            Some((q, _)) => self.matching_among(&searcher, &*q, &allowed, &reach)?,
            None => HashSet::new(),
        };
        let rest: HashSet<DocId> = allowed.into_iter().filter(|id| !found.contains(id)).collect();
        let semantic = semantic.filter(|(_, store)| !store.is_empty());
        if let (Some(semantic), true, false) = (semantic, query.has_text(), rest.is_empty()) {
            let close =
                self.semantic_candidates(&searcher, semantic, query, meaning_filter(query, &groups)?, &reach)?;
            found.extend(close.into_iter().map(|hit| hit.0).filter(|id| rest.contains(id)));
        }
        Ok(found)
    }
}
