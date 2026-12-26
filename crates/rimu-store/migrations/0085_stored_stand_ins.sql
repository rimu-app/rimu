-- An earlier version stored what stands in for the header of an encrypted message
-- it could not read (no subject and this preview) as if it had been read. Such a
-- row is told by that text. A message whose own subject is empty has the same
-- one: all of these are looked at again, and no rule goes by them until then.
UPDATE message SET encryption_known = 0
    WHERE encrypted = 1 AND encryption_known = 1 AND subject = '' AND preview = 'Encrypted message';
