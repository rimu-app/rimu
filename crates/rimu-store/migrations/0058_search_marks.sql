-- `is:answered` and `is:forwarded` in a search also look for the marks kept
-- with the message (0057), which few messages have.
CREATE INDEX message_sent_marks ON message (sent_marks) WHERE sent_marks != 0;
