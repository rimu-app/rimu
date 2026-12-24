-- Names stored before the parser dropped the characters that force a
-- direction on the text after them (embeddings, overrides and isolates,
-- U+202A to U+202E and U+2066 to U+2069): with them a sender or a file can
-- show another name than it has.
UPDATE message SET from_name = nullif(trim(
    replace(replace(replace(replace(replace(replace(replace(replace(replace(from_name,
        char(8234), ''),
        char(8235), ''),
        char(8236), ''),
        char(8237), ''),
        char(8238), ''),
        char(8294), ''),
        char(8295), ''),
        char(8296), ''),
        char(8297), '')
), '')
WHERE from_name GLOB '*[' || char(8234) || '-' || char(8238, 8294) || '-' || char(8297) || ']*';
UPDATE address SET name = nullif(trim(
    replace(replace(replace(replace(replace(replace(replace(replace(replace(name,
        char(8234), ''),
        char(8235), ''),
        char(8236), ''),
        char(8237), ''),
        char(8238), ''),
        char(8294), ''),
        char(8295), ''),
        char(8296), ''),
        char(8297), '')
), '')
WHERE name GLOB '*[' || char(8234) || '-' || char(8238, 8294) || '-' || char(8297) || ']*';
UPDATE attachment SET filename = nullif(trim(
    replace(replace(replace(replace(replace(replace(replace(replace(replace(filename,
        char(8234), ''),
        char(8235), ''),
        char(8236), ''),
        char(8237), ''),
        char(8238), ''),
        char(8294), ''),
        char(8295), ''),
        char(8296), ''),
        char(8297), '')
), '')
WHERE filename GLOB '*[' || char(8234) || '-' || char(8238, 8294) || '-' || char(8297) || ']*';
