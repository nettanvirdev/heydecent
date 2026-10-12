//! Shared networking (HTTP.swift): one keep-alive client, so the connection `warm` opens is reused by
//! the real request; a Server-Sent Events parser; HTTP failures as `ProviderError`s.

use super::ProviderError;
use std::io::Read;
use std::sync::OnceLock;
use std::time::Duration;

pub struct Request {
    pub method: &'static str,
    pub url: String,
    /// Names lowercase.
    pub headers: Vec<(&'static str, String)>,
    pub body: Vec<u8>,
    /// Longest wait for the response to start (and, for a plain answer, to arrive).
    pub timeout: Duration,
}

impl Request {
    pub fn header(&self, name: &str) -> Option<&str> {
        self.headers.iter().find(|(k, _)| *k == name).map(|(_, v)| v.as_str())
    }
}

pub struct Response {
    pub status: u16,
    /// Reads may fail with `Interrupted` while nothing has arrived yet (the mock does, so a cancel is noticed): retry.
    pub body: Box<dyn Read + Send>,
}

/// Every real request goes through this: no cookies, keep-alive (a warmed connection lives 90 s).
fn agent() -> &'static ureq::Agent {
    static AGENT: OnceLock<ureq::Agent> = OnceLock::new();
    AGENT.get_or_init(|| {
        ureq::Agent::config_builder()
            .http_status_as_error(false)
            .max_idle_age(Duration::from_secs(90))
            .user_agent("HeyDecent/1.0 (Windows)")
            .build()
            .into()
    })
}

/// Sends `req` to the network, or to the in-process mock API (`mock::handle`).
pub fn send(req: &Request, mock: bool) -> Result<Response, ProviderError> {
    if mock {
        return Ok(super::mock::handle(req));
    }
    fn setup<B>(mut b: ureq::RequestBuilder<B>, req: &Request) -> ureq::RequestBuilder<B> {
        for (k, v) in &req.headers {
            b = b.header(*k, v.as_str());
        }
        b.config()
            .timeout_connect(Some(Duration::from_secs(10)))
            .timeout_recv_response(Some(req.timeout))
            // a streamed answer may run long as long as it keeps coming (URLSession's resource timeout)
            .timeout_recv_body(Some(req.timeout.max(Duration::from_secs(300))))
            .build()
    }
    let a = agent();
    let sent = match req.method {
        "GET" => setup(a.get(&req.url), req).call(),
        "HEAD" => setup(a.head(&req.url), req).call(),
        _ => setup(a.post(&req.url), req).send(&req.body[..]),
    };
    let response = sent.map_err(|e| ProviderError::Network(e.to_string()))?;
    Ok(Response { status: response.status().as_u16(), body: Box::new(response.into_body().into_reader()) })
}

/// Opens a connection to `url`'s host without caring about the answer, so the request that follows
/// a few seconds later skips DNS + TCP + TLS. Fire-and-forget.
pub fn warm(url: &str) {
    let req = Request { method: "HEAD", url: url.to_owned(), headers: Vec::new(), body: Vec::new(), timeout: Duration::from_secs(10) };
    std::thread::spawn(move || {
        if let Ok(r) = send(&req, false) {
            read_body(r); // to the end, so the connection goes back to the pool
        }
    });
}

/// At most 64 KB of a response body.
pub fn read_body(r: Response) -> Vec<u8> {
    let mut out = Vec::new();
    let mut body = r.body.take(64 * 1024);
    let mut buf = [0u8; 8192];
    loop {
        match body.read(&mut buf) {
            Ok(0) => break,
            Ok(n) => out.extend_from_slice(&buf[..n]),
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
            Err(_) => break,
        }
    }
    out
}

/// Generic status → error mapping shared by the providers (they special-case on top of this).
pub fn provider_error(status: u16, message: String) -> ProviderError {
    match status {
        400 | 404 | 413 | 422 => ProviderError::BadRequest(message),
        401 => ProviderError::Unauthorized,
        403 => ProviderError::Forbidden,
        429 => ProviderError::RateLimited,
        503 | 529 => ProviderError::Overloaded,
        _ => ProviderError::Server(status, message),
    }
}

/// True for errors worth one quick retry (busy server or a dropped connection).
pub fn is_retryable(e: &ProviderError) -> bool {
    matches!(e, ProviderError::Overloaded | ProviderError::Network(_))
}

// MARK: Server-Sent Events

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SseEvent {
    /// The `event:` field, or None when the event had none (then it's a "message").
    pub event: Option<String>,
    /// `data:` lines joined with "\n".
    pub data: String,
}

/// Incremental SSE parser. Feed it bytes in pieces of any size; it returns each event when its terminating
/// blank line arrives. Handles LF, CRLF and CR line endings, comments, multi-line data and a UTF-8 BOM.
#[derive(Default)]
pub struct SseParser {
    line: Vec<u8>,
    last_was_cr: bool,
    event: Option<String>,
    data_lines: Vec<String>,
    has_data: bool,
    saw_first_byte: bool,
}

impl SseParser {
    pub fn push(&mut self, byte: u8) -> Option<SseEvent> {
        if self.last_was_cr {
            self.last_was_cr = false;
            if byte == b'\n' {
                return None; // the LF of a CRLF
            }
        }
        match byte {
            b'\n' => self.end_line(),
            b'\r' => {
                self.last_was_cr = true;
                self.end_line()
            }
            _ => {
                self.line.push(byte);
                None
            }
        }
    }

    pub fn push_bytes(&mut self, bytes: &[u8]) -> Vec<SseEvent> {
        bytes.iter().filter_map(|&b| self.push(b)).collect()
    }

    /// Call at end of stream: dispatches a final event that wasn't followed by a blank line.
    pub fn finish(&mut self) -> Option<SseEvent> {
        if !self.line.is_empty() {
            self.end_line();
        }
        self.dispatch()
    }

    fn end_line(&mut self) -> Option<SseEvent> {
        let mut line = std::mem::take(&mut self.line);
        if !self.saw_first_byte {
            self.saw_first_byte = true;
            if line.starts_with(&[0xEF, 0xBB, 0xBF]) {
                line.drain(..3);
            }
        }
        if line.is_empty() {
            return self.dispatch();
        }
        if line[0] == b':' {
            return None; // comment
        }
        let text = String::from_utf8_lossy(&line);
        let (field, value) = match text.find(':') {
            Some(i) => {
                let v = &text[i + 1..];
                (&text[..i], v.strip_prefix(' ').unwrap_or(v))
            }
            None => (&*text, ""),
        };
        match field {
            "event" => self.event = Some(value.to_owned()),
            "data" => {
                self.data_lines.push(value.to_owned());
                self.has_data = true;
            }
            _ => {} // id, retry: not used by these APIs
        }
        None
    }

    fn dispatch(&mut self) -> Option<SseEvent> {
        let event = self.event.take();
        let lines = std::mem::take(&mut self.data_lines);
        let had = std::mem::take(&mut self.has_data);
        (had || event.is_some()).then(|| SseEvent { event, data: lines.join("\n") })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sse_events_survive_arbitrary_byte_splits() {
        let stream = "\u{FEFF}: hello comment\r\nevent: message_start\r\ndata: {\"type\":\"message_start\"}\r\n\r\n".to_owned()
            + "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"delta\":{\"text\":\"h\u{E9}llo \u{1F600}\"}}\n\n"
            + "data: line one\ndata: line two\n\n"
            + "event: ping\rdata: {}\r\r"
            + "event: message_stop\ndata: {\"type\":\"message_stop\"}"; // no trailing blank line
        let bytes = stream.as_bytes();
        let ev = |e: Option<&str>, d: &str| SseEvent { event: e.map(str::to_owned), data: d.to_owned() };
        let expected = vec![
            ev(Some("message_start"), "{\"type\":\"message_start\"}"),
            ev(Some("content_block_delta"), "{\"type\":\"content_block_delta\",\"delta\":{\"text\":\"h\u{E9}llo \u{1F600}\"}}"),
            ev(None, "line one\nline two"),
            ev(Some("ping"), "{}"),
            ev(Some("message_stop"), "{\"type\":\"message_stop\"}"),
        ];
        let mut splits: Vec<Vec<usize>> = (1..=9).map(|n| vec![n]).collect();
        splits.push(vec![3, 1, 7, 2, 11, 1, 1, 5]);
        for pattern in splits {
            let mut parser = SseParser::default();
            let mut got = Vec::new();
            let (mut i, mut p) = (0, 0);
            while i < bytes.len() {
                let n = pattern[p % pattern.len()];
                got.extend(parser.push_bytes(&bytes[i..(i + n).min(bytes.len())]));
                i += n;
                p += 1;
            }
            got.extend(parser.finish());
            assert_eq!(got, expected, "split {pattern:?}");
        }
    }
}
