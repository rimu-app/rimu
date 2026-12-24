-- Find a stored message by its Message-ID. Every downloaded message is
-- looked up this way (is it the server's copy of a message filed here after
-- sending?), and so is the message a draft answers or forwards. Without an
-- index on the id each lookup read all messages of the account.
CREATE INDEX message_by_header_id ON message (account_id, message_id);
