//! Turning a clear connection to an IMAP server into one ready for TLS
//! (STARTTLS, RFC 3501 6.2.1 and RFC 9051 6.2.1).
//!
//! Everything said before TLS is up can be read and changed by anyone on the
//! way, so as little as possible is said and nothing of it is kept: the
//! server's greeting, `CAPABILITY`, `STARTTLS`. The answers decide only
//! whether to go on. In particular
//!
//! - a server that does not offer STARTTLS, or refuses it, is not used;
//! - a greeting that says the connection is already signed in (`PREAUTH`) is
//!   refused: STARTTLS is not allowed then, and going on would leave the
//!   session in clear;
//! - bytes that came after the answer to STARTTLS are refused: they were not
//!   protected, and a client that kept them would take them for the server's
//!   first words under TLS (response injection). Bytes still on their way
//!   end up in the TLS handshake, which fails on them;
//! - what the server said it can do is forgotten: the sync asks again when
//!   it is needed, under TLS. No text of the server's is put in an error
//!   either.

use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};

use crate::error::{Result, SyncError};

/// Longest line and most bytes read ahead before TLS is up.
const MAX_LINE: usize = 8 * 1024;
/// Most lines the server may send before TLS is up.
const MAX_LINES: usize = 64;
/// Tag of the CAPABILITY command.
const CAPABILITY_TAG: &str = "T1";
/// Tag of the STARTTLS command.
const STARTTLS_TAG: &str = "T2";

/// A conversation with a server before TLS is up.
struct ClearLines<'a, S> {
    /// The clear connection.
    stream: &'a mut S,
    /// Bytes read and not yet taken as a line.
    buffer: Vec<u8>,
    /// Lines taken so far.
    lines: usize,
}

/// The error for a server that cannot be used with STARTTLS.
///
/// Input: what was wrong, in our own words. Returns the error, which
/// [`SyncError::while_connecting`] groups as "not a secure connection".
fn refused(what: &str) -> SyncError {
    SyncError::Tls(what.to_string())
}

impl<S: AsyncRead + AsyncWrite + Unpin> ClearLines<'_, S> {
    /// Read the server's next line.
    ///
    /// Returns it without its line end, invalid UTF-8 replaced; an error
    /// when the connection ends, or the server sends too long a line or too
    /// many of them.
    async fn next(&mut self) -> Result<String> {
        self.lines += 1;
        if self.lines > MAX_LINES {
            return Err(refused("the server said too much before STARTTLS"));
        }
        loop {
            if let Some(end) = self.buffer.iter().position(|byte| *byte == b'\n') {
                let line: Vec<u8> = self.buffer.drain(..=end).collect();
                return Ok(String::from_utf8_lossy(&line).trim_end().to_string());
            }
            if self.buffer.len() > MAX_LINE {
                return Err(refused("the server sent too long a line before STARTTLS"));
            }
            let mut chunk = [0u8; 1024];
            let read = self.stream.read(&mut chunk).await?;
            if read == 0 {
                return Err(SyncError::Io(std::io::ErrorKind::UnexpectedEof.into()));
            }
            self.buffer.extend_from_slice(&chunk[..read]);
        }
    }

    /// Send a command and read up to its tagged answer.
    ///
    /// Inputs: the command's tag, its name and who to show each untagged
    /// line that comes before the answer. Returns whether the answer is OK.
    async fn run(&mut self, tag: &str, command: &str, mut untagged: impl FnMut(&str)) -> Result<bool> {
        self.stream.write_all(format!("{tag} {command}\r\n").as_bytes()).await?;
        self.stream.flush().await?;
        loop {
            let line = self.next().await?;
            match line.split_once(' ') {
                Some((first, rest)) if first == tag => return Ok(first_word_is(rest, "OK")),
                Some(("*", rest)) => untagged(rest),
                Some(_) | None => return Err(refused("the server's answer before STARTTLS makes no sense")),
            }
        }
    }
}

/// Whether a text starts with a word.
///
/// Inputs: the text and the word; letter case is ignored. Returns true when
/// the text's first word is it.
fn first_word_is(text: &str, word: &str) -> bool {
    text.split_whitespace().next().is_some_and(|first| first.eq_ignore_ascii_case(word))
}

/// Ask a server on a clear connection to start TLS.
///
/// Input: a fresh connection, before the server's greeting. Reads the
/// greeting, checks that STARTTLS is offered and asks for it. Returns once
/// the server agreed: the next bytes on the connection must be the TLS
/// handshake. Fails when the server is already signed in or says goodbye,
/// does not offer or refuses STARTTLS, or sent anything after its answer;
/// the connection must be dropped then, and nothing was sent on it but
/// CAPABILITY and STARTTLS.
pub(crate) async fn ask_for_tls<S: AsyncRead + AsyncWrite + Unpin>(stream: &mut S) -> Result<()> {
    let mut clear = ClearLines { stream, buffer: Vec::new(), lines: 0 };
    let greeting = clear.next().await?;
    if !greeting.strip_prefix("* ").is_some_and(|rest| first_word_is(rest, "OK")) {
        // PREAUTH, BYE, or no IMAP server at all.
        return Err(refused("the server's greeting does not allow STARTTLS"));
    }
    // The greeting may list capabilities too; asking is the same for every server.
    let mut offered = false;
    let answered = clear
        .run(CAPABILITY_TAG, "CAPABILITY", |line| {
            if first_word_is(line, "CAPABILITY") {
                offered |= line.split_whitespace().skip(1).any(|word| word.eq_ignore_ascii_case("STARTTLS"));
            }
        })
        .await?;
    if !answered || !offered {
        return Err(refused("STARTTLS is not offered"));
    }
    if !clear.run(STARTTLS_TAG, "STARTTLS", |_| {}).await? {
        return Err(refused("the server refused STARTTLS"));
    }
    if !clear.buffer.is_empty() {
        return Err(refused("the server sent data in clear after STARTTLS"));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::{AsyncBufReadExt, BufReader};

    /// Run [`ask_for_tls`] against a server that answers from a script.
    ///
    /// Inputs: the greeting and the answers to the first, second, ...
    /// command, each sent in one piece; the server hangs up after the last.
    /// Returns the result and the lines the client sent.
    async fn against(greeting: &str, answers: &[&str]) -> (Result<()>, Vec<String>) {
        let (mut client, server) = tokio::io::duplex(64 * 1024);
        let (greeting, answers) = (greeting.to_string(), answers.iter().map(|a| a.to_string()).collect::<Vec<_>>());
        let serving = tokio::spawn(async move {
            let (read, mut write) = tokio::io::split(server);
            let mut lines = BufReader::new(read).lines();
            let mut seen = Vec::new();
            write.write_all(greeting.as_bytes()).await.unwrap();
            for answer in answers {
                let Ok(Some(line)) = lines.next_line().await else { return seen };
                seen.push(line);
                write.write_all(answer.as_bytes()).await.unwrap();
            }
            write.shutdown().await.unwrap();
            while let Ok(Some(line)) = lines.next_line().await {
                seen.push(line);
            }
            seen
        });
        let result = ask_for_tls(&mut client).await;
        drop(client);
        (result, serving.await.unwrap())
    }

    /// The usual greeting.
    const GREETING: &str = "* OK ready\r\n";
    /// The usual answer to CAPABILITY.
    const OFFERED: &str = "* CAPABILITY IMAP4rev1 STARTTLS LOGINDISABLED\r\nT1 OK done\r\n";

    #[tokio::test]
    async fn a_server_that_offers_starttls_is_asked_for_it() {
        let (result, sent) = against(GREETING, &[OFFERED, "T2 OK begin TLS\r\n"]).await;
        result.unwrap();
        assert_eq!(sent, ["T1 CAPABILITY", "T2 STARTTLS"]);
        // Letter case does not matter.
        let (result, _) =
            against("* ok hi\r\n", &["* capability imap4rev1 StartTLS\r\nT1 ok\r\n", "* OK soon\r\nT2 ok go\r\n"])
                .await;
        result.unwrap();
    }

    /// Everything that is not a plain yes ends the connection as "not
    /// secure", after nothing but the two commands was sent.
    #[tokio::test]
    async fn anything_but_a_plain_yes_is_refused() {
        let long = format!("* OK {}\r\n", "x".repeat(MAX_LINE + 2048));
        let many = "* OK still here\r\n".repeat(MAX_LINES + 1);
        let injected = "T2 OK begin TLS\r\n* CAPABILITY IMAP4rev1 AUTH=PLAIN\r\n";
        let cases: &[(&str, &str, &[&str], usize)] = &[
            ("already signed in", "* PREAUTH welcome back\r\n", &[OFFERED, "T2 OK\r\n"], 0),
            ("goodbye", "* BYE too busy\r\n", &[], 0),
            ("not IMAP", "220 smtp.example.org ESMTP\r\n", &[], 0),
            ("hangs up", "", &[], 0),
            ("a line without end", &long, &[], 0),
            ("not offered", GREETING, &["* CAPABILITY IMAP4rev1 XSTARTTLS\r\nT1 OK done\r\n"], 1),
            (
                "offered only by the greeting",
                "* OK [CAPABILITY IMAP4rev1 STARTTLS] ready\r\n",
                &["* CAPABILITY IMAP4rev1\r\nT1 OK done\r\n"],
                1,
            ),
            ("CAPABILITY refused", GREETING, &["* CAPABILITY STARTTLS\r\nT1 BAD what\r\n"], 1),
            ("endless", GREETING, &[&many], 1),
            ("no sense", GREETING, &["+ go ahead\r\n"], 1),
            ("refused", GREETING, &[OFFERED, "T2 NO not now\r\n"], 2),
            ("unknown", GREETING, &[OFFERED, "T2 BAD what\r\n"], 2),
            ("more after the yes", GREETING, &[OFFERED, injected], 2),
            ("part of a line after the yes", GREETING, &[OFFERED, "T2 OK\r\n*"], 2),
            // Sent early, the answer to a command not given yet does not count.
            ("answers in advance", GREETING, &["* CAPABILITY STARTTLS\r\nT1 OK\r\nT2 OK\r\n* OK [X] y\r\n", ""], 2),
        ];
        for (what, greeting, answers, commands) in cases {
            let (result, sent) = against(greeting, answers).await;
            let error = result.expect_err(what).while_connecting("h.example", 143);
            assert!(
                matches!(&error, SyncError::Connect { problem: crate::ConnectProblem::NotSecure, .. }),
                "{what}: {error:?}"
            );
            assert_eq!(sent, ["T1 CAPABILITY", "T2 STARTTLS"][..*commands], "{what}");
        }
    }
}
