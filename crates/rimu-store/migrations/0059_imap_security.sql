-- How the connection to an account's IMAP server is encrypted: 'tls' from
-- the first byte, or 'starttls' for a server that offers TLS only after
-- STARTTLS (usually on port 143). Accounts saved before this column always
-- used 'tls', and keep it whatever their port.
ALTER TABLE account ADD COLUMN imap_security TEXT NOT NULL DEFAULT 'tls';
