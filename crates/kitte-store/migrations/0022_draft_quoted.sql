-- The original message a forward draft carries apart from its Markdown: the
-- HTML fragment that follows the user's text in the HTML part, and its
-- plain-text counterpart. Both NULL for a draft without a quoted original.
ALTER TABLE draft ADD COLUMN quoted_html TEXT;
ALTER TABLE draft ADD COLUMN quoted_text TEXT;
