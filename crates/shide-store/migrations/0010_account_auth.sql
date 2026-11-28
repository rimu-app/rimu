-- How an account signs in: 'password' (password or app password) or
-- 'google' (OAuth; the Keychain holds a refresh token instead of a password).
ALTER TABLE account ADD COLUMN auth TEXT NOT NULL DEFAULT 'password';
