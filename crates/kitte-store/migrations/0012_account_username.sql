-- The name an account signs in with, when it differs from its e-mail address
-- (NULL means the address is the user name).
ALTER TABLE account ADD COLUMN username TEXT;
