-- Previews stored before the parser learned to drop invisible padding: some
-- newsletters fill the hidden first line of a message with zero-width
-- characters, or with their HTML names written out ("&zwnj; &zwnj; ..."), and
-- the list, notifications and the system's search showed that as text. New
-- mail is cleaned by `preview_of` in kitte-mime; this strips the same padding
-- from the rows already here (what is left may be empty) and hands them to
-- the system's index again.
--
-- The characters: 8204 zero-width non-joiner, 847 combining grapheme joiner,
-- 8203 zero-width space, 65279 byte-order mark, 173 soft hyphen.
UPDATE message
   SET preview = trim(replace(replace(replace(replace(replace(replace(replace(replace(replace(replace(replace(replace(replace(replace(replace(replace(replace(replace(preview, '&zwnj;' || ' ', ''), '&zwnj;', ''), '&nbsp;' || ' ', ''), '&nbsp;', ''), '&#847;' || ' ', ''), '&#847;', ''), '&#8204;' || ' ', ''), '&#8204;', ''), char(8204) || ' ', ''), char(8204), ''), char(847) || ' ', ''), char(847), ''), char(8203) || ' ', ''), char(8203), ''), char(65279) || ' ', ''), char(65279), ''), char(173) || ' ', ''), char(173), '')),
       system_search = 0
 WHERE instr(preview, '&zwnj;') > 0
       OR instr(preview, '&nbsp;') > 0
       OR instr(preview, '&#847;') > 0
       OR instr(preview, '&#8204;') > 0
       OR instr(preview, char(8204)) > 0
       OR instr(preview, char(847)) > 0
       OR instr(preview, char(8203)) > 0
       OR instr(preview, char(65279)) > 0
       OR instr(preview, char(173)) > 0;
