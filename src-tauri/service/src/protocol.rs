//! What the window and the service say to each other over the named pipe.
//!
//! The window sends one request, three lines of text: the protocol's name and
//! version, the address of its ElixirKit channel, and its launch token. The
//! service answers with one line, `started` or `error <reason>`. After that the
//! pipe carries nothing: it only shows each side that the other is still there.

/// The service's name in Windows, and of the account it runs under.
pub const SERVICE: &str = "OSNotepad";
/// Windows makes this account together with the service. It has no password and
/// nobody can sign in with it.
pub const ACCOUNT: &str = r"NT SERVICE\OSNotepad";
/// That account's fixed id: `S-1-5-80-` and the SHA-1 of the service's name in
/// capitals (`sc showsid OSNotepad` prints it).
pub const ACCOUNT_SID: &str = "S-1-5-80-690769105-1935914692-3563648300-1587060543-1358497472";
pub const PIPE: &str = r"\\.\pipe\OSNotepad";

const HELLO: &str = "OSNotepad 1";
/// The longest request or answer, in bytes.
pub const MAX_MESSAGE: usize = 512;

#[derive(Debug, PartialEq, Eq)]
pub struct Request {
    /// `tcp://127.0.0.1:<port>`, the address of the window's ElixirKit channel.
    pub pubsub_url: String,
    /// 64 lowercase hex characters (32 random bytes).
    pub token: String,
}

impl Request {
    pub fn to_text(&self) -> String {
        format!("{HELLO}\n{}\n{}\n", self.pubsub_url, self.token)
    }

    /// Reads a request. Both values are passed on to the backend, so each must
    /// have exactly the shape the window gives it.
    pub fn parse(text: &[u8]) -> Option<Request> {
        let text = std::str::from_utf8(text).ok()?;
        let mut lines = text.strip_suffix('\n')?.split('\n');
        let (hello, url, token) = (lines.next()?, lines.next()?, lines.next()?);
        (hello == HELLO && valid_pubsub_url(url) && valid_token(token) && lines.next().is_none())
            .then(|| Request {
                pubsub_url: url.into(),
                token: token.into(),
            })
    }
}

/// The service's answer as text. A reason is one short line.
pub fn answer(result: Result<(), &str>) -> String {
    match result {
        Ok(()) => "started\n".into(),
        Err(reason) => {
            let reason: String = reason
                .chars()
                .map(|c| if c.is_control() { ' ' } else { c })
                .take(100)
                .collect();
            format!("error {reason}\n")
        }
    }
}

/// Reads the service's answer.
pub fn parse_answer(text: &[u8]) -> Result<(), String> {
    match std::str::from_utf8(text).map(str::trim_end) {
        Ok("started") => Ok(()),
        Ok(text) => Err(text.strip_prefix("error ").unwrap_or("no answer").into()),
        Err(_) => Err("no answer".into()),
    }
}

fn valid_pubsub_url(value: &str) -> bool {
    value.strip_prefix("tcp://127.0.0.1:").is_some_and(|port| {
        port.len() <= 5
            && port.bytes().all(|b| b.is_ascii_digit())
            && port.parse::<u16>().is_ok_and(|port| port != 0)
    })
}

fn valid_token(value: &str) -> bool {
    value.len() == 64
        && value
            .bytes()
            .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn request() -> Request {
        Request {
            pubsub_url: "tcp://127.0.0.1:41234".into(),
            token: "a1".repeat(32),
        }
    }

    #[test]
    fn a_request_is_read_back_as_it_was_sent() {
        let text = request().to_text();
        assert!(text.len() <= MAX_MESSAGE);
        assert_eq!(Request::parse(text.as_bytes()), Some(request()));
    }

    #[test]
    fn a_request_of_any_other_shape_is_refused() {
        let text = request().to_text();
        for bad in [
            text.replace("OSNotepad 1", "OSNotepad 2"),
            text.replace("127.0.0.1", "192.168.1.2"),
            text.replace("41234", "99999"),
            text.replace("41234", "0"),
            text.replace("41234", "4 -eval x"),
            text.replace("a1a1", "A1A1"),
            text.replace("a1a1", "a1"),
            text.trim_end().into(),
            format!("{text}more\n"),
            String::new(),
        ] {
            assert_eq!(Request::parse(bad.as_bytes()), None, "{bad:?}");
        }
        assert_eq!(Request::parse(&[0xff, 0xfe, b'\n']), None);
    }

    #[test]
    fn an_answer_says_started_or_why_not() {
        assert_eq!(parse_answer(answer(Ok(())).as_bytes()), Ok(()));
        let text = answer(Err("too many windows\nare open"));
        assert_eq!(
            parse_answer(text.as_bytes()),
            Err("too many windows are open".into())
        );
        assert!(answer(Err(&"é".repeat(500))).len() <= MAX_MESSAGE);
        assert_eq!(parse_answer(b""), Err("no answer".into()));
    }
}
