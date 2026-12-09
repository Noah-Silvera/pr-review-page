mod backup;
mod watch;

use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Map, Value};
use flate2::{write::GzEncoder, Compression};
use std::io::{Cursor, Read, Write};
use std::net::{SocketAddr, TcpListener};
use std::process::exit;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;
use std::time::Duration;
use tiny_http::{Header, Method, Request, Response, Server};

const MAX_BODY: u64 = 20 * 1024 * 1024;
const SCHEMA: &str = "
CREATE TABLE IF NOT EXISTS pages(key TEXT PRIMARY KEY, created TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS page_files(key TEXT NOT NULL, path TEXT NOT NULL, content BLOB NOT NULL, PRIMARY KEY(key, path));
CREATE TABLE IF NOT EXISTS assets(path TEXT PRIMARY KEY, content BLOB NOT NULL, gz BLOB NOT NULL);
CREATE TABLE IF NOT EXISTS docs(key TEXT NOT NULL, collection TEXT NOT NULL, id TEXT NOT NULL, data TEXT NOT NULL, version INTEGER NOT NULL, PRIMARY KEY(key, collection, id));
CREATE TABLE IF NOT EXISTS changes(seq INTEGER PRIMARY KEY AUTOINCREMENT, key TEXT NOT NULL, collection TEXT NOT NULL, id TEXT NOT NULL, deleted INTEGER NOT NULL, version INTEGER NOT NULL);
CREATE INDEX IF NOT EXISTS changes_key_seq ON changes(key, seq);
CREATE TABLE IF NOT EXISTS settings(id INTEGER PRIMARY KEY CHECK(id=1), data TEXT NOT NULL, version INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS backup_status(id INTEGER PRIMARY KEY CHECK(id=1), at TEXT NOT NULL, file TEXT, ok INTEGER NOT NULL, error TEXT);
CREATE TABLE IF NOT EXISTS watch_status(id INTEGER PRIMARY KEY CHECK(id=1), at TEXT NOT NULL, ok INTEGER NOT NULL, error TEXT);
CREATE TABLE IF NOT EXISTS watch_seen(key TEXT PRIMARY KEY, updated_at TEXT NOT NULL, head_sha TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS dispatched_reviews(key TEXT PRIMARY KEY, at TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS review_requested(key TEXT PRIMARY KEY, since INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS dispatches(id INTEGER PRIMARY KEY AUTOINCREMENT, key TEXT NOT NULL, kind TEXT NOT NULL, started_at TEXT NOT NULL, finished_at TEXT, exit_code INTEGER, log TEXT, error TEXT);
";
const ISO: &str = "%Y-%m-%dT%H:%M:%SZ";
const STAMP: &str = "%Y%m%dT%H%M%SZ";

struct Config {
    hosts: Vec<String>,
}

struct ApiErr {
    status: u16,
    code: &'static str,
    message: String,
    index: Option<usize>,
    current: Option<i64>,
}

impl ApiErr {
    fn new(status: u16, code: &'static str, message: &str) -> Self {
        ApiErr { status, code, message: message.to_string(), index: None, current: None }
    }
    fn at(mut self, index: usize) -> Self {
        self.index = Some(index);
        self
    }
    fn into_out(self) -> Out {
        let mut e = Map::new();
        e.insert("code".into(), json!(self.code));
        e.insert("message".into(), json!(self.message));
        if let Some(i) = self.index {
            e.insert("index".into(), json!(i));
        }
        if let Some(c) = self.current {
            e.insert("current".into(), json!(c));
        }
        Out::json(self.status, json!({ "error": e }))
    }
}

impl From<rusqlite::Error> for ApiErr {
    fn from(e: rusqlite::Error) -> Self {
        eprintln!("db error: {e}");
        ApiErr::new(500, "internal", "database error")
    }
}

struct Out {
    status: u16,
    body: Vec<u8>,
    ctype: String,
    location: Option<String>,
    immutable: bool,
    gzip: bool,
}

impl Out {
    fn json(status: u16, v: Value) -> Out {
        Out { status, body: v.to_string().into_bytes(), ctype: "application/json".into(), location: None, immutable: false, gzip: false }
    }
}

type Res = Result<Out, ApiErr>;

fn bad(code: &'static str, msg: &str) -> ApiErr {
    ApiErr::new(400, code, msg)
}

fn name_ok(s: &str, extra: &[char], max: usize) -> bool {
    !s.is_empty()
        && s.len() <= max
        && s.chars().all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-' || extra.contains(&c))
}

fn id_ok(s: &str) -> bool {
    name_ok(s, &[], 100)
}

fn repo_part_ok(s: &str) -> bool {
    name_ok(s, &['.'], 100) && s != "." && s != ".."
}

fn file_ok(s: &str) -> bool {
    name_ok(s, &['.'], 100)
}

fn make_key(owner: &str, repo: &str, n: &str) -> Result<String, ApiErr> {
    let n_ok = !n.is_empty() && n.len() <= 9 && n.bytes().all(|b| b.is_ascii_digit());
    if repo_part_ok(owner) && repo_part_ok(repo) && n_ok {
        Ok(format!("{owner}/{repo}/{n}"))
    } else {
        Err(bad("bad_key", "invalid page key"))
    }
}

struct Args {
    addr: SocketAddr,
    db: String,
    hosts: Vec<String>,
    threads: usize,
    idle_exit: Option<u64>,
    backup: backup::Config,
    watch: watch::Config,
}

fn json_argv(v: &str) -> Option<Vec<String>> {
    serde_json::from_str::<Vec<String>>(v).ok().filter(|a| !a.is_empty())
}

fn parse_args() -> Args {
    let mut bind = None;
    let mut db = None;
    let mut hosts = Vec::new();
    let mut threads = 1usize;
    let mut idle_exit = None;
    let mut backup = backup::Config::default();
    let mut watch = watch::Config::default();
    let mut args = std::env::args().skip(1);
    while let Some(a) = args.next() {
        if a == "--no-backup" {
            backup.on = false;
            continue;
        }
        let v = args.next();
        match (a.as_str(), v) {
            ("--bind", Some(v)) => bind = Some(v),
            ("--db", Some(v)) => db = Some(v),
            ("--allow-host", Some(v)) => hosts.push(v),
            ("--threads", Some(v)) => threads = v.parse().unwrap_or(0),
            ("--idle-exit", Some(v)) => match v.parse::<u64>() {
                Ok(n) if n > 0 => idle_exit = Some(n),
                _ => usage(),
            },
            ("--backup-dir", Some(v)) => backup.dir = Some(v.into()),
            ("--backup-keep", Some(v)) => match v.parse::<usize>() {
                Ok(n) if (1..=365).contains(&n) => backup.keep = n,
                _ => usage(),
            },
            ("--state-dir", Some(v)) => watch.state_dir = Some(v.into()),
            ("--gh", Some(v)) => watch.gh = v,
            ("--watch-interval", Some(v)) => match v.parse::<u64>() {
                Ok(n) if n >= 60 => watch.interval = Duration::from_secs(n),
                _ => usage(),
            },
            ("--watch-interval-ms", Some(v)) => match v.parse::<u64>() {
                Ok(n) if n > 0 => watch.interval = Duration::from_millis(n),
                _ => usage(),
            },
            ("--round-settle", Some(v)) => match v.parse::<u64>() {
                Ok(n) if n <= 86400 => watch.round_settle = Duration::from_secs(n),
                _ => usage(),
            },
            ("--round-settle-ms", Some(v)) => match v.parse::<u64>() {
                Ok(n) => watch.round_settle = Duration::from_millis(n),
                _ => usage(),
            },
            ("--review-settle", Some(v)) => match v.parse::<u64>() {
                Ok(n) if n <= 86400 => watch.review_settle = Duration::from_secs(n),
                _ => usage(),
            },
            ("--review-settle-ms", Some(v)) => match v.parse::<u64>() {
                Ok(n) => watch.review_settle = Duration::from_millis(n),
                _ => usage(),
            },
            ("--gh-timeout-ms", Some(v)) => match v.parse::<u64>() {
                Ok(n) if n > 0 => watch.gh_timeout = Duration::from_millis(n),
                _ => usage(),
            },
            ("--watch-repo", Some(v)) => match v.split_once('/') {
                Some((o, r)) if repo_part_ok(o) && repo_part_ok(r) => watch.repos.push((o.to_string(), r.to_string())),
                _ => usage(),
            },
            ("--sync-command", Some(v)) => watch.sync = Some(json_argv(&v).unwrap_or_else(|| usage())),
            ("--round-status-command", Some(v)) => watch.round_status = Some(json_argv(&v).unwrap_or_else(|| usage())),
            ("--review-command", Some(v)) => watch.review = Some(json_argv(&v).unwrap_or_else(|| usage())),
            ("--round-command", Some(v)) => watch.round = Some(json_argv(&v).unwrap_or_else(|| usage())),
            _ => usage(),
        }
    }
    let addr: SocketAddr = match bind.as_deref().map(str::parse) {
        Some(Ok(a)) => a,
        _ => usage(),
    };
    if addr.ip().is_unspecified() {
        eprintln!("refusing to bind an unspecified address: {}", addr.ip());
        exit(2);
    }
    match db {
        Some(db) if !hosts.is_empty() && threads > 0 => Args { addr, db, hosts, threads, idle_exit, backup, watch },
        _ => usage(),
    }
}

fn usage() -> ! {
    eprintln!("usage: review-site --bind <ip:port> --db <path> --allow-host <host[:port]> [--allow-host ...] [--threads N] [--idle-exit SECS]");
    eprintln!("       [--backup-dir DIR] [--backup-keep N] [--no-backup] [--state-dir DIR] [--gh PATH] [--watch-interval SECS] [--round-settle SECS] [--review-settle SECS] [--watch-repo owner/name ...]");
    eprintln!("       [--sync-command JSON] [--round-status-command JSON] [--review-command JSON] [--round-command JSON]");
    exit(2);
}

fn utc_now(conn: &Connection, fmt: &str) -> String {
    conn.query_row("SELECT strftime(?1, 'now')", [fmt], |r| r.get(0)).unwrap_or_default()
}

fn setting_bool(conn: &Connection, key: &str) -> Option<bool> {
    stored_settings(conn).ok().and_then(|(s, _)| s.get(key).and_then(Value::as_bool))
}

fn setting_int(conn: &Connection, key: &str) -> Option<i64> {
    stored_settings(conn).ok().and_then(|(s, _)| s.get(key).and_then(Value::as_i64))
}

// A service manager (systemd socket activation, launchd) can open the port itself and start this
// process on the first request. Then the socket is inherited and must be on the same loopback
// address as --bind; otherwise we bind --bind ourselves.
fn listener(addr: SocketAddr) -> Result<Server, Box<dyn std::error::Error + Send + Sync>> {
    match inherited_socket() {
        Some(l) => {
            let got = l.local_addr()?;
            if got.ip() != addr.ip() || got.port() != addr.port() {
                eprintln!("the inherited socket is on {got}, not --bind {addr}; refusing to serve it");
                exit(2);
            }
            Server::from_listener(l, None)
        }
        None => Server::http(addr),
    }
}

#[cfg(target_os = "linux")]
fn inherited_socket() -> Option<TcpListener> {
    use std::os::unix::io::FromRawFd;
    let for_us = std::env::var("LISTEN_PID").ok()?.parse::<u32>().ok()? == std::process::id();
    let fds = std::env::var("LISTEN_FDS").ok()?.parse::<i32>().ok()?;
    if for_us && fds == 1 {
        std::env::remove_var("LISTEN_PID");
        std::env::remove_var("LISTEN_FDS");
        let inherited = unsafe { TcpListener::from_raw_fd(3) };
        Some(match inherited.try_clone() {
            Ok(cloexec) => cloexec,
            Err(_) => inherited,
        })
    } else {
        None
    }
}

#[cfg(target_os = "macos")]
fn inherited_socket() -> Option<TcpListener> {
    use std::os::raw::{c_char, c_int};
    use std::os::unix::io::FromRawFd;
    extern "C" {
        fn launch_activate_socket(name: *const c_char, fds: *mut *mut c_int, cnt: *mut usize) -> c_int;
    }
    let mut fds: *mut c_int = std::ptr::null_mut();
    let mut count = 0usize;
    let rc = unsafe { launch_activate_socket(b"Listeners\0".as_ptr() as *const c_char, &mut fds, &mut count) };
    if rc == 0 && count == 1 && !fds.is_null() {
        Some(unsafe { TcpListener::from_raw_fd(*fds) })
    } else {
        None
    }
}

#[cfg(not(any(target_os = "linux", target_os = "macos")))]
fn inherited_socket() -> Option<TcpListener> {
    None
}

fn open_db(path: &str) -> rusqlite::Result<Connection> {
    let conn = Connection::open(path)?;
    conn.busy_timeout(Duration::from_millis(5000))?;
    conn.query_row("PRAGMA journal_mode=WAL", [], |r| r.get::<_, String>(0))?;
    Ok(conn)
}

fn main() {
    let Args { addr, db, hosts, threads, idle_exit, backup, watch } = parse_args();
    let init = open_db(&db).and_then(|c| c.execute_batch(SCHEMA));
    if let Err(e) = init {
        eprintln!("cannot open database {db}: {e}");
        exit(1);
    }
    let server = match listener(addr) {
        Ok(s) => Arc::new(s),
        Err(e) => {
            eprintln!("cannot bind {addr}: {e}");
            exit(1);
        }
    };
    backup::spawn(&backup, &db);
    let dispatcher = watch::start(watch, &db);
    let cfg = Arc::new(Config { hosts });
    let last = Arc::new(AtomicU64::new(now_ms()));
    let mut handles = Vec::new();
    for _ in 0..threads {
        let last = last.clone();
        let server = server.clone();
        let cfg = cfg.clone();
        let dispatcher = dispatcher.clone();
        let conn = match open_db(&db) {
            Ok(c) => c,
            Err(e) => {
                eprintln!("cannot open database {db}: {e}");
                exit(1);
            }
        };
        handles.push(std::thread::spawn(move || {
            loop {
                match server.recv_timeout(Duration::from_millis(500)) {
                    Ok(Some(req)) => {
                        last.store(now_ms(), Ordering::Relaxed);
                        serve(req, &conn, &cfg);
                        last.store(now_ms(), Ordering::Relaxed);
                    }
                    Ok(None) => {
                        if let Some(limit) = idle_exit {
                            if now_ms().saturating_sub(last.load(Ordering::Relaxed)) >= limit * 1000
                                && !dispatcher.busy()
                                && setting_bool(&conn, "watch_on") == Some(false)
                            {
                                exit(0);
                            }
                        }
                    }
                    Err(_) => break,
                }
            }
        }));
    }
    for h in handles {
        let _ = h.join();
    }
}

fn now_ms() -> u64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0)
}

fn header(req: &Request, name: &str) -> Option<String> {
    req.headers()
        .iter()
        .find(|h| h.field.as_str().as_str().eq_ignore_ascii_case(name))
        .map(|h| h.value.as_str().to_string())
}

fn respond(req: Request, out: Out) {
    let h = |k: &str, v: &str| Header::from_bytes(k.as_bytes(), v.as_bytes()).unwrap();
    let mut r = Response::new(
        tiny_http::StatusCode(out.status),
        vec![
            h("Content-Type", &out.ctype),
            h("Cache-Control", if out.immutable { "public, max-age=31536000, immutable" } else { "no-store" }),
        ],
        Cursor::new(out.body.clone()),
        Some(out.body.len()),
        None,
    );
    if out.immutable {
        r.add_header(h("Vary", "Accept-Encoding"));
    }
    if out.gzip {
        r.add_header(h("Content-Encoding", "gzip"));
    }
    if let Some(l) = out.location {
        r.add_header(h("Location", &l));
    }
    let _ = req.respond(r);
}

fn serve(mut req: Request, conn: &Connection, cfg: &Config) {
    let out = match guard(&mut req, cfg).and_then(|body| route(&req, conn, &body)) {
        Ok(o) => o,
        Err(e) => e.into_out(),
    };
    respond(req, out);
}

fn guard(req: &mut Request, cfg: &Config) -> Result<Vec<u8>, ApiErr> {
    let host = header(req, "Host").unwrap_or_default();
    if !cfg.hosts.iter().any(|h| *h == host) {
        return Err(ApiErr::new(403, "bad_host", "host not allowed"));
    }
    let method = req.method().clone();
    if method == Method::Options {
        return Err(ApiErr::new(405, "method_not_allowed", "OPTIONS not supported"));
    }
    if method != Method::Put && method != Method::Post {
        return Ok(Vec::new());
    }
    let origin_err = || ApiErr::new(403, "bad_request_origin", "request origin not allowed");
    let ctype = header(req, "Content-Type").unwrap_or_default();
    let mime = ctype.split(';').next().unwrap_or("").trim();
    if !mime.eq_ignore_ascii_case("application/json") || header(req, "X-Review-Site").as_deref() != Some("1") {
        return Err(origin_err());
    }
    if let Some(origin) = header(req, "Origin") {
        let ok = cfg
            .hosts
            .iter()
            .any(|h| origin == format!("http://{h}") || origin == format!("https://{h}"));
        if !ok {
            return Err(origin_err());
        }
    }
    let too_big = || ApiErr::new(413, "too_large", "body exceeds 20 MB");
    if req.body_length().is_some_and(|n| n as u64 > MAX_BODY) {
        return Err(too_big());
    }
    let mut body = Vec::new();
    req.as_reader()
        .take(MAX_BODY + 1)
        .read_to_end(&mut body)
        .map_err(|_| bad("bad_request", "cannot read body"))?;
    if body.len() as u64 > MAX_BODY {
        return Err(too_big());
    }
    Ok(body)
}

fn query_param(query: &str, name: &str) -> Option<String> {
    query.split('&').find_map(|kv| {
        let (k, v) = kv.split_once('=').unwrap_or((kv, ""));
        (k == name).then(|| v.to_string())
    })
}

fn query_params(query: &str, name: &str) -> Vec<String> {
    query
        .split('&')
        .filter_map(|kv| {
            let (k, v) = kv.split_once('=').unwrap_or((kv, ""));
            (k == name).then(|| v.to_string())
        })
        .collect()
}

fn route(req: &Request, conn: &Connection, body: &[u8]) -> Res {
    let url = req.url().to_string();
    let (path, query) = url.split_once('?').unwrap_or((&url, ""));
    let segs: Vec<&str> = path.split('/').collect();
    let method = req.method();
    let not_found = || ApiErr::new(404, "not_found", "not found");
    match (method, segs.as_slice()) {
        (Method::Get, ["", "healthz"]) => Ok(Out { status: 200, body: b"ok".to_vec(), ctype: "text/plain".into(), location: None, immutable: false, gzip: false }),
        (Method::Get, ["", ""]) => dashboard(conn, query),
        (Method::Get, ["", "settings"]) => settings_page(conn),
        (Method::Get, ["", "api", "settings"]) => get_settings(conn),
        (Method::Get, ["", "a", file]) => asset(conn, file, accepts_gzip(header(req, "Accept-Encoding").as_deref())),
        (Method::Put, ["", "api", "settings"]) => put_settings(conn, body),
        (m, ["", "api", owner, repo, n, rest @ ..]) => {
            let key = make_key(owner, repo, n)?;
            match (m, rest) {
                (Method::Get, ["page"]) => get_page(conn, &key),
                (Method::Put, ["page"]) => put_page(conn, &key, body),
                (Method::Get, ["docs"]) => list_docs(conn, &key, query),
                (Method::Get, ["doc", c, id]) => get_doc(conn, &key, c, id),
                (Method::Post, ["write"]) => write(conn, &key, body),
                (Method::Get, ["changes"]) => changes(conn, &key, query),
                _ => Err(not_found()),
            }
        }
        (Method::Get, ["", "r", owner, repo, n, rest @ ..]) => {
            let key = make_key(owner, repo, n)?;
            match rest {
                [] => Ok(Out { status: 301, body: Vec::new(), ctype: "text/plain".into(), location: Some(format!("{path}/")), immutable: false, gzip: false }),
                [""] => static_file(conn, &key, "index.html", false),
                [file] => static_file(conn, &key, file, accepts_gzip(header(req, "Accept-Encoding").as_deref())),
                _ => Err(not_found()),
            }
        }
        _ => Err(not_found()),
    }
}

fn page_exists(conn: &Connection, key: &str) -> Result<bool, ApiErr> {
    Ok(conn
        .query_row("SELECT 1 FROM pages WHERE key=?1", [key], |_| Ok(()))
        .optional()?
        .is_some())
}

fn page_files(conn: &Connection, key: &str) -> Result<Vec<String>, ApiErr> {
    let mut st = conn.prepare("SELECT path FROM page_files WHERE key=?1 ORDER BY path")?;
    let rows = st.query_map([key], |r| r.get::<_, String>(0))?;
    Ok(rows.collect::<Result<_, _>>()?)
}

fn page_json(conn: &Connection, key: &str) -> Result<Value, ApiErr> {
    let created: String = conn.query_row("SELECT created FROM pages WHERE key=?1", [key], |r| r.get(0))?;
    Ok(json!({ "key": key, "created": created, "files": page_files(conn, key)? }))
}

fn get_page(conn: &Connection, key: &str) -> Res {
    if !page_exists(conn, key)? {
        return Err(ApiErr::new(404, "not_found", "page not found"));
    }
    Ok(Out::json(200, page_json(conn, key)?))
}

fn parse_json(body: &[u8]) -> Result<Value, ApiErr> {
    serde_json::from_slice(body).map_err(|_| bad("bad_json", "body is not valid JSON"))
}

fn transaction<T>(conn: &Connection, f: impl FnOnce() -> Result<T, ApiErr>) -> Result<T, ApiErr> {
    conn.execute_batch("BEGIN IMMEDIATE")?;
    let r = f().and_then(|v| conn.execute_batch("COMMIT").map(|_| v).map_err(ApiErr::from));
    if r.is_err() {
        let _ = conn.execute_batch("ROLLBACK");
    }
    r
}

fn put_page(conn: &Connection, key: &str, body: &[u8]) -> Res {
    let v = parse_json(body)?;
    let files = v
        .get("files")
        .and_then(Value::as_object)
        .ok_or_else(|| bad("bad_request", "files object required"))?;
    let replace = v.get("replace").and_then(Value::as_bool).unwrap_or(false);
    for (path, content) in files {
        if !file_ok(path) || !content.is_string() {
            return Err(bad("bad_request", "invalid file path or content"));
        }
    }
    if !files.contains_key("index.html") {
        return Err(bad("bad_request", "index.html is required"));
    }
    let created = transaction(conn, || {
        let exists = page_exists(conn, key)?;
        if exists && !replace {
            return Err(ApiErr::new(409, "exists", "page already exists"));
        }
        if exists {
            conn.execute("DELETE FROM page_files WHERE key=?1", [key])?;
        } else {
            conn.execute("INSERT INTO pages(key, created) VALUES(?1, strftime('%Y-%m-%dT%H:%M:%SZ','now'))", [key])?;
        }
        for (path, content) in files {
            let bytes = content.as_str().unwrap_or("").as_bytes();
            if !hashed(path) {
                conn.execute("INSERT INTO page_files(key, path, content) VALUES(?1, ?2, ?3)", params![key, path, bytes])?;
            } else if conn.query_row("SELECT 1 FROM assets WHERE path=?1", [path], |_| Ok(())).optional()?.is_none() {
                let mut enc = GzEncoder::new(Vec::new(), Compression::best());
                enc.write_all(bytes).map_err(|_| ApiErr::new(500, "internal", "gzip failed"))?;
                let gz = enc.finish().map_err(|_| ApiErr::new(500, "internal", "gzip failed"))?;
                conn.execute("INSERT INTO assets(path, content, gz) VALUES(?1, ?2, ?3)", params![path, bytes, gz])?;
            }
        }
        Ok(!exists)
    })?;
    Ok(Out::json(if created { 201 } else { 200 }, page_json(conn, key)?))
}

fn parse_data(s: &str) -> Value {
    serde_json::from_str(s).unwrap_or(Value::Null)
}

fn list_docs(conn: &Connection, key: &str, query: &str) -> Res {
    let collection = query_param(query, "collection");
    if let Some(c) = &collection {
        if !id_ok(c) {
            return Err(bad("bad_key", "invalid collection"));
        }
    }
    let mut st = conn.prepare(
        "SELECT collection, id, data, version FROM docs WHERE key=?1 AND (?2 IS NULL OR collection=?2) ORDER BY collection, id",
    )?;
    let rows = st.query_map(params![key, collection], |r| {
        Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?, r.get::<_, String>(2)?, r.get::<_, i64>(3)?))
    })?;
    let mut docs = Vec::new();
    for row in rows {
        let (c, id, data, version) = row?;
        let mut d = json!({ "id": id, "data": parse_data(&data), "version": version });
        if collection.is_none() {
            d["collection"] = json!(c);
        }
        docs.push(d);
    }
    let seq: i64 = conn.query_row("SELECT COALESCE(MAX(seq), 0) FROM changes WHERE key=?1", [key], |r| r.get(0))?;
    Ok(Out::json(200, json!({ "docs": docs, "seq": seq })))
}

fn get_doc(conn: &Connection, key: &str, c: &str, id: &str) -> Res {
    if !id_ok(c) || !id_ok(id) {
        return Err(bad("bad_key", "invalid collection or id"));
    }
    let row = conn
        .query_row(
            "SELECT data, version FROM docs WHERE key=?1 AND collection=?2 AND id=?3",
            params![key, c, id],
            |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?)),
        )
        .optional()?;
    match row {
        Some((data, version)) => Ok(Out::json(200, json!({ "id": id, "data": parse_data(&data), "version": version }))),
        None => Err(ApiErr::new(404, "not_found", "doc not found")),
    }
}

fn write(conn: &Connection, key: &str, body: &[u8]) -> Res {
    let v = parse_json(body)?;
    let ops = v
        .get("ops")
        .and_then(Value::as_array)
        .filter(|o| !o.is_empty())
        .ok_or_else(|| bad("bad_request", "ops array required"))?;
    let (results, seq) = transaction(conn, || {
        if !page_exists(conn, key)? {
            return Err(ApiErr::new(404, "no_page", "page does not exist"));
        }
        let mut results = Vec::new();
        for (i, op) in ops.iter().enumerate() {
            results.push(apply_op(conn, key, op).map_err(|e| e.at(i))?);
        }
        Ok((results, conn.last_insert_rowid()))
    })?;
    Ok(Out::json(200, json!({ "results": results, "seq": seq })))
}

fn apply_op(conn: &Connection, key: &str, op: &Value) -> Result<Value, ApiErr> {
    let obj = op.as_object().ok_or_else(|| bad("bad_request", "op must be an object"))?;
    let text = |f: &str| obj.get(f).and_then(Value::as_str).unwrap_or("");
    let (kind, coll, id) = (text("op"), text("collection"), text("id"));
    if !id_ok(coll) || !id_ok(id) {
        return Err(bad("bad_key", "invalid collection or id"));
    }
    let if_version = match obj.get("if_version") {
        None | Some(Value::Null) => None,
        Some(v) => Some(v.as_i64().ok_or_else(|| bad("bad_request", "if_version must be an integer"))?),
    };
    let data = match (kind, obj.get("data")) {
        ("set" | "update" | "create", Some(Value::Object(d))) => Some(d),
        ("set" | "update" | "create", _) => return Err(bad("bad_request", "data object required")),
        ("delete", _) => None,
        _ => return Err(bad("bad_request", "unknown op")),
    };
    let current: Option<(i64, String)> = conn
        .query_row(
            "SELECT version, data FROM docs WHERE key=?1 AND collection=?2 AND id=?3",
            params![key, coll, id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()?;
    let cur_version = current.as_ref().map_or(0, |c| c.0);
    if if_version.is_some_and(|v| v != cur_version) {
        let mut e = ApiErr::new(409, "version_conflict", "version does not match");
        e.current = Some(cur_version);
        return Err(e);
    }
    let version = cur_version + 1;
    let deleted = kind == "delete";
    match (kind, &current) {
        ("update" | "delete", None) => return Err(ApiErr::new(404, "not_found", "doc not found")),
        ("create", Some(_)) => return Err(ApiErr::new(409, "exists", "doc already exists")),
        _ => {}
    }
    if deleted {
        conn.execute(
            "DELETE FROM docs WHERE key=?1 AND collection=?2 AND id=?3",
            params![key, coll, id],
        )?;
    } else {
        let mut merged = data.cloned().unwrap_or_default();
        if kind == "update" {
            let mut base = match parse_data(&current.as_ref().map_or("{}", |c| c.1.as_str())) {
                Value::Object(m) => m,
                _ => Map::new(),
            };
            base.extend(merged);
            merged = base;
        }
        conn.execute(
            "INSERT INTO docs(key, collection, id, data, version) VALUES(?1, ?2, ?3, ?4, ?5)
             ON CONFLICT(key, collection, id) DO UPDATE SET data=excluded.data, version=excluded.version",
            params![key, coll, id, Value::Object(merged).to_string(), version],
        )?;
    }
    conn.execute(
        "INSERT INTO changes(key, collection, id, deleted, version) VALUES(?1, ?2, ?3, ?4, ?5)",
        params![key, coll, id, deleted as i64, version],
    )?;
    Ok(json!({ "collection": coll, "id": id, "version": version, "deleted": deleted }))
}

fn changes(conn: &Connection, key: &str, query: &str) -> Res {
    let since: i64 = match query_param(query, "since") {
        None => 0,
        Some(s) => s.parse().map_err(|_| bad("bad_request", "since must be an integer"))?,
    };
    let mut st = conn.prepare(
        "SELECT c.seq, c.collection, c.id, c.deleted, c.version, d.data
         FROM changes c LEFT JOIN docs d ON d.key=c.key AND d.collection=c.collection AND d.id=c.id
         WHERE c.key=?1 AND c.seq>?2 ORDER BY c.seq LIMIT 1000",
    )?;
    let rows = st.query_map(params![key, since], |r| {
        Ok((
            r.get::<_, i64>(0)?,
            r.get::<_, String>(1)?,
            r.get::<_, String>(2)?,
            r.get::<_, i64>(3)?,
            r.get::<_, i64>(4)?,
            r.get::<_, Option<String>>(5)?,
        ))
    })?;
    let mut list = Vec::new();
    let mut seq = since;
    for row in rows {
        let (s, collection, id, deleted, version, data) = row?;
        seq = seq.max(s);
        let mut c = json!({ "seq": s, "collection": collection, "id": id, "deleted": deleted != 0, "version": version });
        if deleted == 0 {
            if let Some(d) = data {
                c["data"] = parse_data(&d);
            }
        }
        list.push(c);
    }
    Ok(Out::json(200, json!({ "seq": seq, "changes": list })))
}

fn html_escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for c in s.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&#39;"),
            _ => out.push(c),
        }
    }
    out
}

const BUCKETS: [&str; 5] = ["review", "posted", "parked", "dropped", "open"];

fn truthy(v: &Option<Value>) -> bool {
    match v {
        None | Some(Value::Null) | Some(Value::Bool(false)) => false,
        Some(Value::Number(n)) => n.as_f64().is_some_and(|f| f != 0.0),
        Some(Value::String(s)) => !s.is_empty(),
        Some(_) => true,
    }
}

fn is_text(v: &Option<Value>, s: &str) -> bool {
    v.as_ref().and_then(Value::as_str) == Some(s)
}

struct Outcome {
    decision: Option<Value>,
    parked: bool,
    github: bool,
    author: Option<Value>,
    commit: bool,
    reason: bool,
    dropped_at: bool,
    gh: Option<Value>,
}

impl Outcome {
    fn bucket(&self, viewer: &Option<Value>) -> Option<&'static str> {
        let decision = |s: &str| is_text(&self.decision, s);
        let theirs = self.github && self.author != *viewer;
        let ruled_out = decision("dropped") && !self.commit && self.reason && !self.github && !self.dropped_at;
        if theirs || ruled_out {
            return None;
        }
        Some(match self.gh.as_ref().and_then(Value::as_str).unwrap_or("none") {
            "posted" => "posted",
            "pending" if self.parked => "parked",
            "pending" if decision("open") => "open",
            "pending" if decision("dropped") => "dropped",
            "pending" => "review",
            _ if self.github => "posted",
            _ if self.parked => "parked",
            _ if decision("approved") || decision("post_now") => "review",
            _ if decision("dropped") => "dropped",
            _ => "open",
        })
    }
}

fn hash53(s: &str) -> String {
    let (mut a, mut b): (u32, u32) = (0xdeadbeef, 0x41c6ce57);
    for c in s.encode_utf16() {
        a = (a ^ c as u32).wrapping_mul(2654435761);
        b = (b ^ c as u32).wrapping_mul(1597334677);
    }
    a = (a ^ (a >> 16)).wrapping_mul(2246822507) ^ (b ^ (b >> 13)).wrapping_mul(3266489909);
    b = (b ^ (b >> 16)).wrapping_mul(2246822507) ^ (a ^ (a >> 13)).wrapping_mul(3266489909);
    let mut n = 4294967296 * (2097151 & b) as u64 + a as u64;
    let mut digits = Vec::new();
    loop {
        digits.push(b"0123456789abcdefghijklmnopqrstuvwxyz"[(n % 36) as usize]);
        n /= 36;
        if n == 0 {
            break;
        }
    }
    digits.iter().rev().map(|&d| d as char).collect()
}

fn hunk_header_len(s: &str) -> Option<usize> {
    let b = s.as_bytes();
    let mut i = 0;
    let lit = |i: &mut usize, t: &str| b[*i..].starts_with(t.as_bytes()).then(|| *i += t.len());
    let digits = |i: &mut usize| {
        let start = *i;
        while b.get(*i).is_some_and(u8::is_ascii_digit) {
            *i += 1;
        }
        (*i > start).then_some(())
    };
    let range = |i: &mut usize| {
        digits(i)?;
        let back = *i;
        if lit(i, ",").is_some() && digits(i).is_none() {
            *i = back;
        }
        Some(())
    };
    lit(&mut i, "@@ -")?;
    range(&mut i)?;
    lit(&mut i, " +")?;
    range(&mut i)?;
    lit(&mut i, " @@")?;
    Some(i)
}

fn viewed_id(file: &Value) -> String {
    let path = file.get("path").and_then(Value::as_str).unwrap_or("");
    let body = [file.get("patch"), file.get("blob")].into_iter().flatten().find(|v| !v.is_null()).and_then(Value::as_str).unwrap_or("");
    let mut out = String::with_capacity(body.len());
    let (mut rest, mut line_start) = (body, true);
    while let Some(c) = rest.chars().next() {
        if let Some(n) = hunk_header_len(rest).filter(|_| line_start) {
            out.push_str("@@");
            rest = &rest[n..];
            line_start = false;
            continue;
        }
        out.push(c);
        rest = &rest[c.len_utf8()..];
        line_start = matches!(c, '\n' | '\r' | '\u{2028}' | '\u{2029}');
    }
    format!("{}-{}", hash53(path), hash53(&out))
}

fn generated(path: &str) -> bool {
    let segments: Vec<&str> = path.split('/').collect();
    let (dirs, base) = segments.split_at(segments.len() - 1);
    dirs.iter().any(|d| *d == "cassette" || *d == "cassettes" || d.starts_with("vcr"))
        || (base[0].len() > ".lock".len() && base[0].ends_with(".lock"))
        || path == "db/schema.rb"
        || path == "db/structure.sql"
        || path.ends_with(".min.js")
        || base[0] == "package-lock.json"
}

fn commit_read(commit: &Value, viewed: &std::collections::HashSet<String>) -> (usize, usize) {
    let files = commit.get("files").and_then(Value::as_array).map_or(&[][..], Vec::as_slice);
    let counted: Vec<&Value> = files.iter().filter(|f| !generated(f.get("path").and_then(Value::as_str).unwrap_or(""))).collect();
    (counted.iter().filter(|f| viewed.contains(&viewed_id(f))).count(), counted.len())
}

fn commits_read(data: &Value, viewed: &std::collections::HashSet<String>) -> (usize, usize) {
    let commits = data.get("commits").and_then(Value::as_array).map_or(&[][..], Vec::as_slice);
    let counted: Vec<(usize, usize)> = commits.iter().map(|c| commit_read(c, viewed)).filter(|&(_, total)| total > 0).collect();
    (counted.iter().filter(|&&(seen, total)| seen == total).count(), counted.len())
}

#[derive(Clone, Copy, PartialEq)]
enum Group {
    NeedsYou,
    Archived,
    Mine,
    Ready,
}

struct DashRow {
    key: String,
    number: String,
    title: String,
    author: String,
    state: String,
    age: Option<f64>,
    own: bool,
    head_moved: bool,
    counts: [i64; 5],
    pending: i64,
    url: String,
    read: (usize, usize),
    viewer: Option<String>,
    reviewed: bool,
    pr_closed: bool,
    requested: Option<Vec<String>>,
    kept: bool,
}

impl DashRow {
    fn closed(&self) -> bool {
        self.pr_closed || self.state == "MERGED" || self.state == "CLOSED"
    }

    fn released(&self) -> bool {
        let (Some(viewer), Some(requested)) = (&self.viewer, &self.requested) else { return false };
        !self.kept && !self.own && !self.reviewed && self.pending == 0 && !requested.contains(viewer)
    }

    fn parked(&self) -> i64 {
        self.counts[2]
    }

    fn total(&self) -> i64 {
        self.counts.iter().sum()
    }

    fn new_push(&self) -> bool {
        self.head_moved && !self.closed() && !self.own
    }

    fn group(&self) -> Group {
        if self.closed() || self.released() {
            Group::Archived
        } else if self.new_push() {
            Group::NeedsYou
        } else if self.own {
            Group::Mine
        } else {
            Group::Ready
        }
    }
}

fn watch_info(conn: &Connection) -> rusqlite::Result<std::collections::HashMap<String, (bool, Option<Vec<String>>)>> {
    let columns: Vec<String> = conn.prepare("SELECT name FROM pragma_table_info('watch_seen')")?.query_map([], |r| r.get(0))?.collect::<Result<_, _>>()?;
    let has = |c: &str| columns.iter().any(|n| n == c);
    if !has("state") {
        return Ok(Default::default());
    }
    let requested = if has("requested") { "requested" } else { "NULL" };
    let mut st = conn.prepare(&format!("SELECT key, state, {requested} FROM watch_seen"))?;
    let rows = st.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, Option<String>>(1)?, r.get::<_, Option<String>>(2)?)))?;
    let mut out = std::collections::HashMap::new();
    for row in rows {
        let (key, state, requested) = row?;
        let requested = requested.and_then(|t| serde_json::from_str::<Vec<String>>(&t).ok());
        out.insert(key, (state.as_deref() == Some("closed"), requested));
    }
    Ok(out)
}

fn dash_rows(conn: &Connection) -> Result<Vec<DashRow>, ApiErr> {
    let json_at = |r: &rusqlite::Row, i: usize| -> rusqlite::Result<Option<Value>> { Ok(r.get::<_, Option<String>>(i)?.map(|s| parse_data(&s))) };
    let text = |v: Option<Value>| v.as_ref().and_then(Value::as_str).unwrap_or("").to_string();
    let mut st = conn.prepare(
        "SELECT p.key, m.data -> '$.pr.title', m.data -> '$.pr.author', m.data -> '$.pr.head_sha',
                (julianday('now') - julianday(json_extract(m.data, '$.built_at'))) * 86400,
                s.data -> '$.viewer', s.data -> '$.pr_state', s.data -> '$.head_sha', s.data -> '$.pending_review.comment_count', m.data -> '$.pr.url', s.data -> '$.reviews', k.data -> '$.keep'
         FROM pages p
         JOIN docs m ON m.key=p.key AND m.collection='review' AND m.id='meta'
         LEFT JOIN docs s ON s.key=p.key AND s.collection='github' AND s.id='snapshot'
         LEFT JOIN docs k ON k.key=p.key AND k.collection='dashboard' AND k.id='keep'
         WHERE p.key LIKE '%/%/%'",
    )?;
    let watched = watch_info(conn)?;
    let mut out = Vec::new();
    let mut viewers = Vec::new();
    let mut rows = st.query([])?;
    while let Some(r) = rows.next()? {
        let key: String = r.get(0)?;
        let author = text(json_at(r, 2)?);
        let built_head = text(json_at(r, 3)?);
        let viewer = json_at(r, 5)?;
        let snap_head = text(json_at(r, 7)?);
        let url = text(json_at(r, 9)?);
        let viewer_name = viewer.as_ref().and_then(Value::as_str).map(str::to_string);
        let reviewed = json_at(r, 10)?
            .as_ref()
            .and_then(Value::as_array)
            .is_some_and(|reviews| reviews.iter().any(|v| v["author"].as_str().is_some_and(|a| Some(a) == viewer_name.as_deref())));
        let (pr_closed, requested) = watched.get(&key).cloned().unwrap_or((false, None));
        out.push(DashRow {
            number: key.rsplit('/').next().unwrap_or("").to_string(),
            title: text(json_at(r, 1)?),
            own: viewer.as_ref().and_then(Value::as_str).is_some_and(|v| v == author),
            author,
            state: text(json_at(r, 6)?),
            age: r.get(4)?,
            head_moved: !built_head.is_empty() && !snap_head.is_empty() && built_head != snap_head,
            counts: [0; 5],
            pending: json_at(r, 8)?.as_ref().and_then(Value::as_i64).unwrap_or(0),
            url: if url.starts_with("https://") || url.starts_with("http://") { url } else { String::new() },
            read: (0, 0),
            viewer: viewer_name,
            reviewed,
            pr_closed,
            requested,
            kept: json_at(r, 11)?.as_ref().and_then(Value::as_bool).unwrap_or(false),
            key,
        });
        viewers.push(viewer);
    }
    let index: std::collections::HashMap<String, usize> = out.iter().enumerate().map(|(i, r)| (r.key.clone(), i)).collect();
    let mut st = conn.prepare(
        "SELECT p.key, f.data -> '$.decision', f.data -> '$.parked', f.data -> '$.source', f.data -> '$.author',
                f.data -> '$.commit', f.data -> '$.reason', f.data -> '$.dropped_at', g.data -> '$.state'
         FROM pages p
         JOIN docs f ON f.key=p.key AND f.collection='findings'
         LEFT JOIN docs g ON g.key=p.key AND g.collection='gh' AND g.id=f.id
         WHERE p.key LIKE '%/%/%'",
    )?;
    let mut rows = st.query([])?;
    while let Some(r) = rows.next()? {
        let Some(&i) = index.get(&r.get::<_, String>(0)?) else { continue };
        let outcome = Outcome {
            decision: json_at(r, 1)?,
            parked: truthy(&json_at(r, 2)?),
            github: is_text(&json_at(r, 3)?, "github"),
            author: json_at(r, 4)?,
            commit: truthy(&json_at(r, 5)?),
            reason: truthy(&json_at(r, 6)?),
            dropped_at: truthy(&json_at(r, 7)?),
            gh: json_at(r, 8)?,
        };
        if let Some(k) = outcome.bucket(&viewers[i]) {
            out[i].counts[BUCKETS.iter().position(|b| *b == k).unwrap()] += 1;
        }
    }
    let mut viewed: std::collections::HashMap<String, std::collections::HashSet<String>> = std::collections::HashMap::new();
    let mut st = conn.prepare("SELECT key, id FROM docs WHERE collection='viewed' AND key LIKE '%/%/%'")?;
    let mut rows = st.query([])?;
    while let Some(r) = rows.next()? {
        viewed.entry(r.get(0)?).or_default().insert(r.get(1)?);
    }
    let mut st = conn.prepare("SELECT content FROM page_files WHERE key=?1 AND path='review-data.json'")?;
    for row in out.iter_mut().filter(|r| r.group() == Group::Ready) {
        let Some(content) = st.query_row([&row.key], |r| r.get::<_, Vec<u8>>(0)).optional()? else { continue };
        let Ok(data) = serde_json::from_slice::<Value>(&content) else { continue };
        row.read = commits_read(&data, viewed.get(&row.key).unwrap_or(&std::collections::HashSet::new()));
    }
    out.sort_by(|a, b| a.age.is_none().cmp(&b.age.is_none()).then_with(|| a.age.unwrap_or(0.0).total_cmp(&b.age.unwrap_or(0.0))));
    Ok(out)
}

fn age_label(secs: Option<f64>) -> String {
    match secs {
        None => String::new(),
        Some(s) if s < 60.0 => "now".to_string(),
        Some(s) if s < 3600.0 => format!("{}m", (s / 60.0) as i64),
        Some(s) if s < 86400.0 => format!("{}h", (s / 3600.0) as i64),
        Some(s) => format!("{}d", (s / 86400.0) as i64),
    }
}

const DASH_CSS: &str = "
:root{--bg:#F4F5F7;--surface:#FFFFFF;--line:#D9DDE3;--line-strong:#8A919C;--line-soft:#EEF0F3;--fg:#16181D;--muted:#586070;--accent:#1F5FD1;--park-bg:#FFF4E5;--park-ink:#B45309;--write-bg:#EAF0FF;--write-ink:#2357D9;--final-ink:#15803D;--dismiss-ink:#475061;--who-l:28%;--you:#0E7490;--on-you:#FFFFFF;--font-ui:Inter,system-ui,-apple-system,\"Segoe UI\",sans-serif;--font-code:\"JetBrains Mono\",ui-monospace,\"SFMono-Regular\",Menlo,monospace}
@media(prefers-color-scheme:dark){:root:not([data-theme=\"light\"]){--bg:#0F1115;--surface:#171A20;--line:#2A2F38;--line-strong:#6B7380;--line-soft:#22262E;--fg:#E7E9EE;--muted:#9AA2B1;--accent:#6E9BFF;--park-bg:#33240F;--park-ink:#F0A65C;--write-bg:#1A2742;--write-ink:#6E9BFF;--final-ink:#5CC98A;--dismiss-ink:#B6BDCB;--who-l:72%;--you:#4FC3D9;--on-you:#0F1115;color-scheme:dark}}
:root[data-theme=\"dark\"]{--bg:#0F1115;--surface:#171A20;--line:#2A2F38;--line-strong:#6B7380;--line-soft:#22262E;--fg:#E7E9EE;--muted:#9AA2B1;--accent:#6E9BFF;--park-bg:#33240F;--park-ink:#F0A65C;--write-bg:#1A2742;--write-ink:#6E9BFF;--final-ink:#5CC98A;--dismiss-ink:#B6BDCB;--who-l:72%;--you:#4FC3D9;--on-you:#0F1115;color-scheme:dark}
body{margin:0;background:var(--bg);color:var(--fg);font:400 14px/1.5 var(--font-ui)}
a{color:var(--accent)}
:focus-visible{outline:2px solid var(--accent);outline-offset:2px}
.sr{position:absolute;left:-9999px}
header{display:flex;flex-wrap:wrap;align-items:center;gap:8px;min-height:56px;padding:0 max(16px,env(safe-area-inset-right,0px)) 0 max(16px,env(safe-area-inset-left,0px));background:var(--surface);border-bottom:1px solid var(--line)}
h1{flex:1;margin:0;padding:14px 0;font-size:17px;font-weight:700}
form{flex:1 1 100%;display:flex;align-items:center;gap:8px;padding-bottom:10px}
input[type=search]{flex:1;min-width:0;box-sizing:border-box;height:40px;padding:0 12px;font:inherit;font-size:15px;color:var(--fg);background:var(--surface);border:1px solid var(--line-strong);border-radius:10px}
.clear{display:inline-flex;align-items:center;min-height:24px;padding:8px 4px;font-size:13px}
main{max-width:1100px;margin:0 auto;padding:8px 0 32px}
h2{margin:0;padding:18px 16px 8px;font-size:12px;font-weight:700;color:var(--muted);letter-spacing:.03em;text-transform:uppercase}
.dlist{list-style:none;margin:0;padding:0;background:var(--surface);border-top:1px solid var(--line);border-bottom:1px solid var(--line)}
.dlist li{display:flex;align-items:center}
.dlist li+li{border-top:1px solid var(--line-soft)}
.ghl{flex:none;display:grid;place-items:center;width:40px;height:40px;margin-right:8px;border-radius:8px;color:var(--muted)}
.ghl:hover{background:var(--line-soft);color:var(--fg)}
.keep{flex:none;height:32px;margin-right:8px;padding:0 12px;border:1px solid var(--line);border-radius:16px;background:var(--surface);color:var(--fg);font:500 13px var(--font-ui);cursor:pointer}
.keep:hover{background:var(--line-soft)}
.keep[aria-pressed=true]{border-color:transparent;background:var(--write-bg);color:var(--write-ink)}
html:not(.js) .keep{display:none}
.pend{display:inline-flex;align-items:center;height:18px;padding:0 7px;border-radius:9px;background:var(--write-bg);color:var(--write-ink);font-weight:600}
.drow{flex:1;min-width:0;display:grid;grid-template-columns:32px minmax(0,1fr) auto;gap:4px 12px;align-items:center;min-height:44px;padding:12px 16px;color:var(--fg);text-decoration:none}
.drow:focus-visible{outline-offset:-2px}
.drow:hover .t{text-decoration:underline}
.av{width:32px;height:32px;border-radius:50%;display:grid;place-items:center;font-size:14px;font-weight:700;color:hsl(var(--hue) 70% calc(var(--who-l) - 12%));background:hsl(var(--hue) 55% var(--who-l) / .15)}
.dmain{min-width:0}
.t{display:-webkit-box;-webkit-box-orient:vertical;-webkit-line-clamp:3;font-size:14.5px;font-weight:600;line-height:20px;overflow:hidden;overflow-wrap:anywhere}
.dmeta{display:flex;gap:8px;margin-top:2px;font-size:12px;color:var(--muted);white-space:nowrap}
.num{font-family:var(--font-code)}
.dprog{grid-column:2;display:flex;align-items:center;gap:8px}
.dprog:empty{display:none}
.segs{flex:1;display:flex;gap:2px}
.segs span{flex:1;height:5px;border-radius:2px;background:var(--line)}
.segs .review{background:var(--final-ink)}
.segs .posted{background:var(--accent)}
.segs .parked{background:var(--park-ink)}
.segs .dropped{background:color-mix(in srgb,var(--dismiss-ink) 45%,var(--surface))}
.n{font-size:12px;font-weight:600}
.ychip{flex:none;display:inline-flex;align-items:center;gap:5px;height:24px;box-sizing:border-box;padding:0 9px;border-radius:12px;border:1px solid var(--line);background:var(--surface);color:var(--muted);font-size:12px;font-weight:600;font-variant-numeric:tabular-nums}
.ychip .ic{width:13px;height:13px;stroke-width:1.6}
.ychip.part{color:var(--you);border-color:color-mix(in srgb,var(--you) 45%,transparent)}
.ychip.full{color:var(--on-you);background:var(--you);border-color:var(--you)}
.dright{grid-column:3;grid-row:1;display:flex;justify-content:flex-end;color:var(--muted)}
.dright:has(.chip){grid-column:2;grid-row:auto;justify-content:flex-start}
.chip{display:inline-flex;align-items:center;gap:6px;height:26px;padding:0 10px;border-radius:13px;font-size:13px;font-weight:500;white-space:nowrap}
.chip.parked{background:var(--park-bg);color:var(--park-ink)}
.chip.push{background:var(--write-bg);color:var(--write-ink)}
.ic{width:16px;height:16px;fill:none;stroke:currentColor;stroke-width:2;stroke-linecap:round;stroke-linejoin:round;flex:none}
.empty{padding:14px 16px;color:var(--muted)}
details summary{cursor:pointer;padding:18px 16px 8px;font-size:12px;font-weight:700;color:var(--muted);letter-spacing:.03em;text-transform:uppercase}
.other h3{margin:0;padding:12px 16px 4px;font-size:13px}
.other ul{list-style:none;margin:0;padding:0;background:var(--surface);border-top:1px solid var(--line);border-bottom:1px solid var(--line)}
.other li{padding:10px 16px}
.other li+li{border-top:1px solid var(--line-soft)}
.other .t{white-space:normal}
.other .m{color:var(--muted);font-size:13px}
.other .m a{text-decoration:underline}
.foot{padding:16px}
.repos{position:relative;flex:none}
.repos .rbtn{list-style:none;display:inline-flex;align-items:center;gap:6px;height:40px;box-sizing:border-box;padding:0 12px;border:1px solid var(--line-strong);border-radius:10px;background:var(--surface);color:var(--fg);font-size:14px;font-weight:600;letter-spacing:0;text-transform:none}
.rbtn::-webkit-details-marker{display:none}
.rbtn::after{content:\"▾\";font-size:11px;color:var(--muted)}
.repos[open] .rbtn{border-color:var(--accent)}
.repos[open] .rbtn::before{content:\"\";position:fixed;inset:0;z-index:10;background:rgb(10 12 20/.45);cursor:default}
.rn{display:inline-flex;align-items:center;height:18px;padding:0 7px;border-radius:9px;background:var(--write-bg);color:var(--write-ink);font-size:12px}
.repos .pick{position:fixed;z-index:11;left:0;right:0;bottom:0;flex-direction:column;align-items:stretch;gap:0;max-height:80vh;padding:0;background:var(--surface);border-top:1px solid var(--line);border-radius:16px 16px 0 0;box-shadow:0 -10px 30px rgb(0 0 0/.25)}
.ptop{padding:12px 12px 4px}
.pick .pq{width:100%}
.plist{flex:1;overflow-y:auto;padding:4px 0}
.prow{display:grid;grid-template-columns:minmax(0,1fr) auto auto;gap:10px;align-items:center;min-height:40px;padding:0 16px;font-size:14px}
.prow[hidden]{display:none}
.prow:not(.org){padding-left:42px}
.prow label{display:flex;align-items:center;gap:10px;min-width:0;cursor:pointer}
.prow input{flex:none;width:16px;height:16px;margin:0;accent-color:var(--accent)}
.prow .nm{overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.org .nm{font-weight:700}
.ct{color:var(--muted);font-size:12px;font-variant-numeric:tabular-nums}
.only{font-size:12px}
.pnone{margin:0;padding:10px 16px;color:var(--muted)}
.pbot{display:flex;align-items:center;justify-content:space-between;gap:8px;padding:10px 16px;border-top:1px solid var(--line);font-size:13px;color:var(--muted)}
.pick button{height:40px;padding:0 18px;border:0;border-radius:8px;background:var(--accent);color:var(--surface);font:inherit;font-size:14px;font-weight:600;cursor:pointer}
.wide,.plive{display:none}
.fchips{display:flex;flex-wrap:wrap;align-items:center;gap:6px;box-sizing:border-box;max-width:1100px;margin:0 auto;padding:12px 16px 0;font-size:13px;color:var(--muted)}
.fchips:empty{display:none}
.fchip{display:inline-flex;align-items:center;gap:2px;height:26px;padding:0 3px 0 10px;border-radius:13px;background:var(--write-bg);color:var(--write-ink);font-weight:600}
.fchip a{display:grid;place-items:center;width:22px;height:22px;border-radius:50%;color:inherit;font-size:15px;text-decoration:none}
.fchip a:hover{background:color-mix(in srgb,var(--write-ink) 15%,transparent)}
@media(min-width:600px){
.repos{order:1}
.repos .rbtn{height:36px;font-size:13px}
.repos[open] .rbtn::before{background:none}
.repos .pick{position:absolute;left:auto;right:0;bottom:auto;top:calc(100% + 6px);width:320px;max-height:70vh;border:1px solid var(--line);border-radius:12px;box-shadow:0 10px 30px rgb(20 24 40/.18)}
.prow{min-height:32px;padding:0 12px}
.prow:not(.org){padding-left:36px}
.pbot{padding:8px 12px}
.only{visibility:hidden}
.prow:hover .only,.prow:focus-within .only{visibility:visible}
.wide{display:inline}
.narrow{display:none}
.js .plive{display:inline}
.js .pick button{display:none}
.fchips{padding:14px 24px 0}
h2,details summary{padding:22px 24px 8px}
header{min-height:60px;padding:0 24px;flex-wrap:nowrap}
form{flex:none;padding:0}
input[type=search]{flex:none;width:240px;height:36px;font-size:14px}
.dlist,.other ul{margin:0 24px;border:1px solid var(--line);border-radius:14px;overflow:hidden}
.drow{grid-template-columns:32px minmax(0,1fr) 200px 130px;padding:14px 18px}
.dprog{grid-column:3;grid-row:1}
.dprog:empty{display:block}
.dright,.dright:has(.chip){grid-column:4;grid-row:1;justify-content:flex-end}
.drow .t{display:block;text-overflow:ellipsis;white-space:nowrap}
.other h3,.foot,.empty{padding-left:24px}
}
";

const DASH_JS: &str = r#"(() => {
document.documentElement.classList.add('js');
const menu = document.getElementById('repos'), form = menu.querySelector('form'), filter = form.querySelector('.pq');
const boxes = [...form.querySelectorAll('input[type=checkbox]')];
const orgs = boxes.filter((b) => b.dataset.org);
const reposOf = (org) => boxes.filter((b) => b.dataset.in === org.dataset.org);
const sync = () => orgs.forEach((org) => { const on = reposOf(org).filter((b) => b.checked).length; org.checked = on === reposOf(org).length; org.indeterminate = on > 0 && !org.checked; });
const address = () => {
  const p = new URLSearchParams();
  form.querySelectorAll('input[type=hidden]').forEach((h) => p.append(h.name, h.value));
  orgs.forEach((org) => (org.checked ? [org] : reposOf(org).filter((b) => b.checked)).forEach((b) => p.append('repo', b.value)));
  const s = p.toString().replaceAll('%2F', '/').replaceAll('%2A', '*');
  return s ? '/?' + s : '/';
};
let seq = 0;
const apply = async () => {
  const url = address(), n = ++seq;
  history.replaceState(null, '', url);
  try {
    const doc = new DOMParser().parseFromString(await (await fetch(url)).text(), 'text/html');
    if (n !== seq) return;
    for (const s of ['form[role=search]', '#chips', 'main', '#repos summary']) document.querySelector(s).replaceWith(doc.querySelector(s));
  } catch { location.href = url; }
};
sync();
form.addEventListener('change', (e) => {
  const b = e.target;
  if (b === filter) return;
  if (b.dataset.org) reposOf(b).forEach((r) => (r.checked = b.checked));
  sync();
  apply();
});
form.addEventListener('submit', (e) => { e.preventDefault(); menu.open = false; });
filter.hidden = false;
filter.addEventListener('input', () => {
  const t = filter.value.trim().toLowerCase();
  let any = false;
  for (const row of form.querySelectorAll('.prow')) {
    const b = row.querySelector('input');
    const hit = !t || b.value.toLowerCase().includes(t) || (!!b.dataset.org && reposOf(b).some((r) => r.value.toLowerCase().includes(t)));
    row.hidden = !hit;
    any ||= hit;
  }
  form.querySelector('.pnone').hidden = any;
});
document.addEventListener('keydown', (e) => { if (e.key === 'Escape' && menu.open) { menu.open = false; menu.querySelector('summary').focus(); } });
document.addEventListener('click', async (e) => {
  const b = e.target.closest('button.keep');
  if (!b) return;
  b.disabled = true;
  const op = b.getAttribute('aria-pressed') === 'true' ? { op: 'delete', collection: 'dashboard', id: 'keep' } : { op: 'set', collection: 'dashboard', id: 'keep', data: { keep: true, at: new Date().toISOString() } };
  try {
    const r = await fetch(`/api/${b.dataset.key}/write`, { method: 'POST', headers: { 'Content-Type': 'application/json', 'X-Review-Site': '1' }, body: JSON.stringify({ ops: [op] }) });
    if (!r.ok) throw new Error(String(r.status));
    await apply();
  } catch { b.disabled = false; }
});
})();"#;

const ICON_PARKED: &str = "<svg class=\"ic\" viewBox=\"0 0 24 24\" aria-hidden=\"true\"><path d=\"M19 21l-7-5-7 5V5a2 2 0 0 1 2-2h10a2 2 0 0 1 2 2z\"/></svg>";
const ICON_PUSH: &str = "<svg class=\"ic\" viewBox=\"0 0 24 24\" aria-hidden=\"true\"><circle cx=\"12\" cy=\"12\" r=\"3\"/><path d=\"M3 12h6m6 0h6\"/></svg>";
const ICON_OUT: &str = "<svg class=\"ic\" viewBox=\"0 0 24 24\" aria-hidden=\"true\"><path d=\"M14 4h6v6M20 4l-9 9M18 14v5a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1V7a1 1 0 0 1 1-1h5\"/></svg>";
const ICON_EYE: &str = "<svg class=\"ic\" viewBox=\"0 0 16 16\" aria-hidden=\"true\"><path d=\"M1.5 8s2.4-4.7 6.5-4.7 6.5 4.7 6.5 4.7-2.4 4.7-6.5 4.7S1.5 8 1.5 8z\"/><circle cx=\"8\" cy=\"8\" r=\"2\"/></svg>";
const ICON_CHEVRON: &str = "<svg class=\"ic\" viewBox=\"0 0 24 24\" aria-hidden=\"true\"><path d=\"m9 18 6-6-6-6\"/></svg>";

fn dash_item(r: &DashRow, hue: f64) -> String {
    let group = r.group();
    let mut meta = vec![format!("<span class=\"num\">#{}</span>", html_escape(&r.number))];
    if r.closed() {
        meta.push(format!("<span>{}</span>", html_escape(&r.state.to_lowercase())));
    } else {
        if group != Group::Ready {
            meta.push(format!("<span>{} findings</span>", r.total()));
        }
        let age = age_label(r.age);
        if !age.is_empty() {
            meta.push(format!("<span>{age}</span>"));
        }
    }
    if r.pending > 0 {
        meta.push(format!("<span class=\"pend\">{} pending<span class=\"sr\"> review comments</span></span>", r.pending));
    }
    let meta = meta.concat();
    let prog = if group == Group::Ready && r.total() > 0 {
        let mut segs = String::new();
        for (i, b) in BUCKETS.iter().enumerate() {
            for _ in 0..r.counts[i] {
                segs.push_str(&format!("<span class=\"{b}\"></span>"));
            }
        }
        format!("<span class=\"segs\" aria-hidden=\"true\">{segs}</span><span class=\"n\">{}/{}<span class=\"sr\"> decided</span></span>", r.total() - r.counts[4], r.total())
    } else {
        String::new()
    };
    let (read, commits) = r.read;
    let prog = if group == Group::Ready && commits > 0 {
        let state = if read == commits { " full" } else if read > 0 { " part" } else { "" };
        format!("{prog}<span class=\"ychip{state}\">{ICON_EYE}{read}/{commits}<span class=\"sr\"> commits read</span></span>")
    } else {
        prog
    };
    let right = if r.parked() > 0 {
        format!("<span class=\"chip parked\">{ICON_PARKED}{} parked</span>", r.parked())
    } else if r.new_push() {
        format!("<span class=\"chip push\">{ICON_PUSH}New push</span>")
    } else {
        ICON_CHEVRON.to_string()
    };
    let title = if r.title.is_empty() { format!("PR {}", html_escape(&r.number)) } else { html_escape(&r.title) };
    let by = if r.author.is_empty() { String::new() } else { format!("<span class=\"sr\"> by {}</span>", html_escape(&r.author)) };
    let initial = r.author.chars().find(|c| c.is_ascii_alphanumeric()).map_or('?', |c| c.to_ascii_uppercase());
    let github = if r.url.is_empty() {
        String::new()
    } else {
        format!("<a class=\"ghl\" href=\"{}\" target=\"_blank\" rel=\"noopener\" aria-label=\"#{} on GitHub\" title=\"Open on GitHub\">{ICON_OUT}</a>", html_escape(&r.url), html_escape(&r.number))
    };
    let keep = if r.closed() || !(r.kept || r.released()) {
        String::new()
    } else {
        format!("<button class=\"keep\" type=\"button\" data-key=\"{}\" aria-pressed=\"{}\">{}</button>", html_escape(&r.key), r.kept, if r.kept { "Kept" } else { "Keep" })
    };
    format!(
        "<li><a class=\"drow\" href=\"/r/{}/\"><span class=\"av\" style=\"--hue: {}\" aria-hidden=\"true\">{initial}</span><span class=\"dmain\"><span class=\"t\">{title}{by}</span><span class=\"dmeta\">{meta}</span></span><span class=\"dprog\">{prog}</span><span class=\"dright\">{right}</span></a>{keep}{github}</li>",
        html_escape(&r.key),
        hue.round(),
    )
}

struct EntryRow {
    key: String,
    created: String,
    section: String,
    group: String,
    title: String,
    subtitle: String,
    status: String,
    link: String,
}

fn entry_sections(conn: &Connection) -> Result<String, ApiErr> {
    let mut st = conn.prepare(
        "SELECT p.key, p.created, d.data FROM pages p
         JOIN docs d ON d.key=p.key AND d.collection='dashboard' AND d.id='entry'
         WHERE NOT EXISTS (SELECT 1 FROM docs m WHERE m.key=p.key AND m.collection='review' AND m.id='meta')",
    )?;
    let pages = st.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?, r.get::<_, String>(2)?)))?;
    let mut rows = Vec::new();
    for p in pages {
        let (key, created, data) = p?;
        let data = parse_data(&data);
        let text = |name: &str| data.get(name).and_then(Value::as_str).unwrap_or("").trim().to_string();
        let link = text("link");
        let section = text("section");
        rows.push(EntryRow {
            created,
            section: if section.is_empty() { "Other pages".to_string() } else { section },
            group: text("group"),
            title: text("title"),
            subtitle: text("subtitle"),
            status: text("status"),
            link: if link.starts_with("https://") || link.starts_with("http://") { link } else { String::new() },
            key,
        });
    }
    let newest = |of: &dyn Fn(&EntryRow) -> bool, rows: &[EntryRow]| rows.iter().filter(|r| of(r)).map(|r| r.created.clone()).max().unwrap_or_default();
    let mut sections: Vec<String> = rows.iter().map(|r| r.section.clone()).collect();
    sections.sort();
    sections.dedup();
    sections.sort_by(|a, b| newest(&|r| &r.section == b, &rows).cmp(&newest(&|r| &r.section == a, &rows)).then_with(|| a.cmp(b)));
    let mut out = String::new();
    for section in &sections {
        out.push_str(&format!("<details class=\"entries\"><summary>{} · {}</summary>", html_escape(section), rows.iter().filter(|r| &r.section == section).count()));
        let mut groups: Vec<String> = rows.iter().filter(|r| &r.section == section).map(|r| r.group.clone()).collect();
        groups.sort();
        groups.dedup();
        groups.sort_by(|a, b| {
            newest(&|r| &r.section == section && &r.group == b, &rows).cmp(&newest(&|r| &r.section == section && &r.group == a, &rows)).then_with(|| a.cmp(b))
        });
        for group in &groups {
            if !group.is_empty() {
                out.push_str(&format!("<h3>{}</h3>", html_escape(group)));
            }
            let mut items: Vec<&EntryRow> = rows.iter().filter(|r| &r.section == section && &r.group == group).collect();
            items.sort_by(|a, b| a.created.cmp(&b.created).then_with(|| a.key.len().cmp(&b.key.len())).then_with(|| a.key.cmp(&b.key)));
            out.push_str("<ul>");
            for r in items {
                let mut meta = Vec::new();
                for part in [&r.subtitle, &r.status] {
                    if !part.is_empty() {
                        meta.push(html_escape(part));
                    }
                }
                meta.push(format!("created {}", html_escape(&r.created)));
                if !r.link.is_empty() {
                    meta.push(format!("<a href=\"{}\">link</a>", html_escape(&r.link)));
                }
                let title = if r.title.is_empty() { html_escape(&r.key) } else { html_escape(&r.title) };
                out.push_str(&format!("<li><div class=\"t\"><a href=\"/r/{}/\">{}</a></div><div class=\"m\">{}</div></li>", html_escape(&r.key), title, meta.join(" · ")));
            }
            out.push_str("</ul>");
        }
        out.push_str("</details>");
    }
    Ok(out)
}

fn form_decode(s: &str) -> String {
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        let hex = b.get(i + 1..i + 3).filter(|h| h.iter().all(u8::is_ascii_hexdigit)).and_then(|h| u8::from_str_radix(std::str::from_utf8(h).ok()?, 16).ok());
        match (b[i], hex) {
            (b'+', _) => out.push(b' '),
            (b'%', Some(v)) => {
                out.push(v);
                i += 2;
            }
            (c, _) => out.push(c),
        }
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

fn form_encode(s: &str) -> String {
    s.bytes()
        .map(|b| match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => (b as char).to_string(),
            b' ' => "+".to_string(),
            _ => format!("%{b:02X}"),
        })
        .collect()
}

fn repo_selection(query: &str) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for raw in query_params(query, "repo") {
        let value = form_decode(&raw).trim().to_lowercase();
        let ok = value.split_once('/').is_some_and(|(org, repo)| repo_part_ok(org) && (repo == "*" || repo_part_ok(repo)));
        if ok && !out.contains(&value) {
            out.push(value);
        }
    }
    out
}

fn in_selection(sel: &[String], repo: &str) -> bool {
    let repo = repo.to_lowercase();
    sel.is_empty() || sel.iter().any(|s| *s == repo || s.strip_suffix('*').is_some_and(|org| repo.starts_with(org)))
}

fn repo_of(key: &str) -> &str {
    key.rsplit_once('/').map_or(key, |(repo, _)| repo)
}

fn repo_options<'a>(keys: impl Iterator<Item = &'a str>) -> Vec<(String, Vec<(String, usize)>)> {
    let mut counts = std::collections::BTreeMap::<&str, usize>::new();
    for key in keys {
        *counts.entry(repo_of(key)).or_default() += 1;
    }
    let mut repos: Vec<(&str, usize)> = counts.into_iter().collect();
    repos.sort_by_key(|(repo, _)| repo.to_lowercase());
    let mut out: Vec<(String, Vec<(String, usize)>)> = Vec::new();
    for (repo, n) in repos {
        let org = repo.split('/').next().unwrap_or("");
        match out.last_mut() {
            Some((last, list)) if last.eq_ignore_ascii_case(org) => list.push((repo.to_string(), n)),
            _ => out.push((org.to_string(), vec![(repo.to_string(), n)])),
        }
    }
    out
}

fn dash_url(q: Option<&str>, repos: &[&str]) -> String {
    let mut parts: Vec<String> = q.map(|q| format!("q={}", form_encode(q))).into_iter().collect();
    parts.extend(repos.iter().map(|r| format!("repo={r}")));
    if parts.is_empty() { "/".to_string() } else { format!("/?{}", parts.join("&")) }
}

fn repo_menu(options: &[(String, Vec<(String, usize)>)], sel: &[String], unmatched: &[&str], q: Option<&str>, picked: usize) -> String {
    let only = |value: &str| html_escape(&dash_url(q, &[value]));
    let mut rows = String::new();
    for (org, repos) in options {
        let on = repos.iter().filter(|(r, _)| !sel.is_empty() && in_selection(sel, r)).count();
        let state = if on == repos.len() { " checked" } else if on > 0 { " data-some" } else { "" };
        let all = format!("{org}/*");
        rows.push_str(&format!(
            "<div class=\"prow org\"><label><input type=\"checkbox\" name=\"repo\" value=\"{}\" data-org=\"{}\"{state}><span class=\"nm\">{}</span></label><span class=\"ct\">{}</span><a class=\"only\" href=\"{}\">only</a></div>",
            html_escape(&all),
            html_escape(org),
            html_escape(org),
            repos.iter().map(|(_, n)| n).sum::<usize>(),
            only(&all)
        ));
        for (repo, n) in repos {
            let checked = if !sel.is_empty() && in_selection(sel, repo) { " checked" } else { "" };
            let name = repo.split_once('/').map_or(repo.as_str(), |(_, name)| name);
            rows.push_str(&format!(
                "<div class=\"prow\"><label><input type=\"checkbox\" name=\"repo\" value=\"{}\" data-in=\"{}\"{checked}><span class=\"nm\">{}</span></label><span class=\"ct\">{n}</span><a class=\"only\" href=\"{}\">only</a></div>",
                html_escape(repo),
                html_escape(org),
                html_escape(name),
                only(repo)
            ));
        }
    }
    let keep: String = unmatched.iter().map(|v| format!("<input type=\"hidden\" name=\"repo\" value=\"{}\">", html_escape(v))).collect();
    let q_input = q.map(|q| format!("<input type=\"hidden\" name=\"q\" value=\"{}\">", html_escape(q))).unwrap_or_default();
    let badge = if picked > 0 { format!("<span class=\"rn\">{picked}</span>") } else { String::new() };
    format!(
        "<details class=\"repos\" id=\"repos\"><summary class=\"rbtn\">Repositories{badge}</summary><form class=\"pick\" method=\"get\" action=\"/\">{q_input}{keep}<div class=\"ptop\"><input type=\"search\" class=\"pq\" placeholder=\"Filter repositories\" aria-label=\"Filter repositories\" hidden></div><div class=\"plist\">{rows}<p class=\"pnone\" hidden>No repository matches.</p></div><div class=\"pbot\"><a class=\"rclear\" href=\"{}\">Clear</a><span class=\"plive\">Applies as you tick</span><button type=\"submit\"><span class=\"wide\">Apply</span><span class=\"narrow\">Show reviews</span></button></div></form></details>",
        html_escape(&dash_url(q, &[]))
    )
}

fn dashboard(conn: &Connection, query: &str) -> Res {
    let q = query_param(query, "q").map(|v| form_decode(&v).trim().to_string()).filter(|v| !v.is_empty());
    let all = dash_rows(conn)?;
    let sel = repo_selection(query);
    let options = repo_options(all.iter().map(|r| r.key.as_str()));
    let mut chips: Vec<(String, String)> = Vec::new();
    for (org, repos) in &options {
        let on: Vec<&String> = repos.iter().map(|(r, _)| r).filter(|r| !sel.is_empty() && in_selection(&sel, r)).collect();
        if !on.is_empty() && on.len() == repos.len() {
            chips.push((org.clone(), format!("{org}/*")));
        } else {
            chips.extend(on.into_iter().map(|r| (r.clone(), r.clone())));
        }
    }
    let unmatched: Vec<&str> = sel.iter().filter(|s| !options.iter().any(|(_, repos)| repos.iter().any(|(r, _)| in_selection(std::slice::from_ref(*s), r)))).map(String::as_str).collect();
    chips.extend(unmatched.iter().map(|s| (s.to_string(), s.to_string())));
    let picked = options.iter().flat_map(|(_, repos)| repos).filter(|(r, _)| !sel.is_empty() && in_selection(&sel, r)).count() + unmatched.len();
    let values: Vec<&str> = chips.iter().map(|(_, v)| v.as_str()).collect();
    let filtered = !sel.is_empty();
    let mut authors: Vec<&str> = all.iter().map(|r| r.author.as_str()).filter(|a| !a.is_empty()).collect();
    authors.sort();
    authors.dedup();
    let hue = |r: &DashRow| (authors.iter().position(|a| *a == r.author).map_or(-1.0, |i| i as f64) * 137.508).rem_euclid(360.0);
    let needle = q.as_deref().map(str::to_lowercase);
    let in_repos: Vec<&DashRow> = all.iter().filter(|r| in_selection(&sel, repo_of(&r.key))).collect();
    let rows: Vec<&DashRow> = in_repos
        .iter()
        .copied()
        .filter(|r| needle.as_ref().is_none_or(|n| [&r.title, &r.author, &format!("#{}", r.number)].iter().any(|f| f.to_lowercase().contains(n.as_str()))))
        .collect();
    let mut lists = String::new();
    for (group, name) in [(Group::NeedsYou, "Needs you"), (Group::Ready, "Ready to review"), (Group::Mine, "Your PRs")] {
        let items: Vec<String> = rows.iter().filter(|r| r.group() == group).map(|r| dash_item(r, hue(r))).collect();
        if !items.is_empty() {
            lists.push_str(&format!("<section><h2>{name} · {}</h2><ul class=\"dlist\">{}</ul></section>", items.len(), items.concat()));
        }
    }
    if filtered && in_repos.is_empty() {
        lists.push_str(&format!("<p class=\"empty\">No reviews in the selected repositories. <a href=\"{}\">Clear</a></p>", html_escape(&dash_url(q.as_deref(), &[]))));
    } else if let (Some(q), true) = (&q, rows.is_empty()) {
        lists.push_str(&format!("<p class=\"empty\">No reviews match “{}”.</p>", html_escape(q)));
    } else if all.is_empty() {
        lists.push_str("<p class=\"empty\">No review pages yet.</p>");
    } else if lists.is_empty() && q.is_none() {
        lists.push_str("<p class=\"empty\">No open review pages.</p>");
    }
    let archived: Vec<String> = rows.iter().filter(|r| r.group() == Group::Archived).map(|r| dash_item(r, hue(r))).collect();
    let archived = if archived.is_empty() {
        String::new()
    } else {
        format!("<details class=\"archived\"{}><summary>Archived · {}</summary><ul class=\"dlist\">{}</ul></details>", if q.is_some() { " open" } else { "" }, archived.len(), archived.concat())
    };
    let commits = if q.is_some() || filtered { String::new() } else { format!("<div class=\"other\">{}</div>", entry_sections(conn)?) };
    let value = q.as_deref().map(html_escape).unwrap_or_default();
    let keep: String = values.iter().map(|v| format!("<input type=\"hidden\" name=\"repo\" value=\"{}\">", html_escape(v))).collect();
    let clear = if q.is_some() { format!("<a class=\"clear\" href=\"{}\">Clear</a>", html_escape(&dash_url(None, &values))) } else { String::new() };
    let chips = if filtered {
        let list: String = chips
            .iter()
            .map(|(label, value)| {
                let rest: Vec<&str> = values.iter().copied().filter(|v| v != value).collect();
                format!("<span class=\"fchip\">{}<a href=\"{}\" aria-label=\"Remove {}\">×</a></span>", html_escape(label), html_escape(&dash_url(q.as_deref(), &rest)), html_escape(label))
            })
            .collect();
        format!("<span>Showing {} of {} ·</span>{list}<a class=\"rclear\" href=\"{}\">Clear</a>", rows.len(), all.len(), html_escape(&dash_url(q.as_deref(), &[])))
    } else {
        String::new()
    };
    let menu = repo_menu(&options, &sel, &unmatched, q.as_deref(), picked);
    let page = format!(
        "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><title>PR Reviews</title><link rel=\"preconnect\" href=\"https://fonts.googleapis.com\"><link href=\"https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600;700&family=JetBrains+Mono:wght@400;500&display=swap\" rel=\"stylesheet\"><style>{DASH_CSS}</style></head><body><header><h1>Reviews</h1>{menu}<form role=\"search\" method=\"get\" action=\"/\"><label class=\"sr\" for=\"q\">Search titles, authors and numbers</label><input type=\"search\" id=\"q\" name=\"q\" value=\"{value}\" placeholder=\"Search\">{keep}{clear}</form></header><div class=\"fchips\" id=\"chips\">{chips}</div><main>{lists}{archived}{commits}<p class=\"foot\"><a href=\"/settings\">Settings</a></p></main><script>{DASH_JS}</script></body></html>"
    );
    Ok(Out { status: 200, body: page.into_bytes(), ctype: "text/html; charset=utf-8".into(), location: None, immutable: false, gzip: false })
}

const SETTINGS_KEYS: [&str; 8] = ["repro_on_request", "repro_attempts", "repro_eager", "watch_on", "dispatch_on", "dispatch_rounds", "dispatch_reviews_per_day", "dispatch_rounds_per_day"];

fn default_settings() -> Value {
    json!({ "repro_on_request": true, "repro_attempts": 2, "repro_eager": false, "watch_on": true, "dispatch_on": false, "dispatch_rounds": false, "dispatch_reviews_per_day": 5, "dispatch_rounds_per_day": 4 })
}

fn bad_settings(msg: &str) -> ApiErr {
    bad("bad_settings", msg)
}

fn check_settings(v: &Value) -> Result<(), ApiErr> {
    let o = v.as_object().ok_or_else(|| bad_settings("settings must be an object"))?;
    if let Some(k) = o.keys().find(|k| !SETTINGS_KEYS.contains(&k.as_str())) {
        return Err(bad_settings(&format!("unknown setting {k}")));
    }
    for k in SETTINGS_KEYS {
        let x = o.get(k).ok_or_else(|| bad_settings(&format!("{k} is required")))?;
        let ok = match k {
            "repro_attempts" => x.as_i64().is_some_and(|n| (1..=5).contains(&n)),
            "dispatch_reviews_per_day" | "dispatch_rounds_per_day" => x.as_i64().is_some_and(|n| (0..=50).contains(&n)),
            _ => x.is_boolean(),
        };
        if !ok {
            let want = match k {
                "repro_attempts" => "an integer from 1 to 5",
                "dispatch_reviews_per_day" | "dispatch_rounds_per_day" => "an integer from 0 to 50",
                _ => "true or false",
            };
            return Err(bad_settings(&format!("{k} must be {want}")));
        }
    }
    Ok(())
}

fn stored_settings(conn: &Connection) -> Result<(Value, i64), ApiErr> {
    let row: Option<(String, i64)> = conn
        .query_row("SELECT data, version FROM settings WHERE id=1", [], |r| Ok((r.get(0)?, r.get(1)?)))
        .optional()?;
    Ok(match row {
        Some((data, version)) => {
            let mut merged = default_settings();
            if let (Some(base), Value::Object(stored)) = (merged.as_object_mut(), parse_data(&data)) {
                base.extend(stored);
            }
            (merged, version)
        }
        None => (default_settings(), 0),
    })
}

fn get_settings(conn: &Connection) -> Res {
    let (settings, version) = stored_settings(conn)?;
    Ok(Out::json(200, json!({ "settings": settings, "version": version, "defaults": default_settings() })))
}

fn put_settings(conn: &Connection, body: &[u8]) -> Res {
    let v = parse_json(body)?;
    let settings = v.get("settings").ok_or_else(|| bad_settings("settings object required"))?;
    check_settings(settings)?;
    let expected = match v.get("if_version") {
        None | Some(Value::Null) => None,
        Some(x) => Some(x.as_i64().ok_or_else(|| bad("bad_request", "if_version must be an integer"))?),
    };
    let version = transaction(conn, || {
        let (_, current) = stored_settings(conn)?;
        if expected.is_some_and(|e| e != current) {
            let mut err = ApiErr::new(409, "version_conflict", "settings changed since they were read");
            err.current = Some(current);
            return Err(err);
        }
        let next = current + 1;
        conn.execute(
            "INSERT INTO settings(id, data, version) VALUES(1, ?1, ?2) ON CONFLICT(id) DO UPDATE SET data=?1, version=?2",
            params![settings.to_string(), next],
        )?;
        Ok(next)
    })?;
    Ok(Out::json(200, json!({ "settings": settings, "version": version })))
}

const SETTINGS_PAGE: &str = r#"<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Review settings</title><style>
:root{--bg:#fff;--fg:#1c1c1e;--mut:#6b6b70;--line:#d9d9de;--acc:#1a56db;--err:#b42318;--ok:#067647}
@media (prefers-color-scheme:dark){:root:not([data-theme="light"]){--bg:#16161a;--fg:#ececf0;--mut:#9a9aa3;--line:#33333a;--acc:#7aa7ff;--err:#ff8a80;--ok:#6ee7a8}}
body{margin:0;background:var(--bg);color:var(--fg);font:16px/1.5 system-ui,sans-serif}
main{max-width:40rem;margin:0 auto;padding:24px 16px}
h1{font-size:1.4rem;margin:0 0 4px}.sub{color:var(--mut);margin:0 0 20px}
.row{border-top:1px solid var(--line);padding:14px 0}.row label{font-weight:600}.row p{margin:4px 0 0;color:var(--mut);font-size:.9rem}
input[type=number]{width:4rem;font:inherit;padding:4px}
button{font:inherit;padding:8px 16px;border:0;border-radius:6px;background:var(--acc);color:#fff;cursor:pointer}
#msg{margin-left:12px}#msg.err{color:var(--err)}#msg.ok{color:var(--ok)}
.st{color:var(--mut);margin:6px 0}.st.err{color:var(--err)}h2{font-size:1.1rem;margin:24px 0 4px}
table{border-collapse:collapse;width:100%;font-size:.85rem}th,td{text-align:left;padding:4px 8px 4px 0;border-top:1px solid var(--line);word-break:break-all}
</style></head><body><main>
<h1>Review settings</h1><p class="sub">These apply to every review on this server. <a href="/">Back to reviews</a></p>
<form id="f">
<div class="row"><label><input type="checkbox" id="repro_on_request"> Try reproductions asked for in a thread</label><p>On: a finding's thread can ask for a repro and it is attempted. Off: the reply says thread repros are off. Default: on.</p></div>
<div class="row"><label for="repro_attempts">Attempts per finding</label> <input type="number" id="repro_attempts" min="1" max="5" step="1"><p>How many times a finding's repro is tried before the result is recorded, 1 to 5. Default: 2.</p></div>
<div class="row"><label><input type="checkbox" id="repro_eager"> Try to reproduce whenever a review can</label><p>On: a review attempts a repro for every finding a spec could show. Off: only when asked. Default: off.</p></div>
<div class="row"><label><input type="checkbox" id="watch_on"> Watch GitHub for changes</label><p>On: the server checks the pages' pull requests for new commits and updates, refreshes a page when its pull request changed, and stays running instead of exiting when idle. Default: on.</p></div>
<div class="row"><label><input type="checkbox" id="dispatch_on"> Start reviews for new review requests</label><p>On: a pull request that asks for your review, in a watched repository and with no page yet, gets a review started once. Default: off.</p></div>
<div class="row"><label><input type="checkbox" id="dispatch_rounds"> Start a new round when a pull request changes</label><p>On (and with the setting above on): an open pull request with a page that changed is checked, and a new round starts when one is due. Default: off.</p></div>
<div class="row"><label for="dispatch_reviews_per_day">Reviews started per day</label> <input type="number" id="dispatch_reviews_per_day" min="0" max="50" step="1"><p>Most reviews started by the server in one UTC day; more wait for the next day. 0 = no cap. Default: 5.</p></div>
<div class="row"><label for="dispatch_rounds_per_day">Rounds started per day</label> <input type="number" id="dispatch_rounds_per_day" min="0" max="50" step="1"><p>Most rounds started by the server in one UTC day; more wait for the next day. 0 = no cap. Default: 4.</p></div>
<button type="submit">Save</button><span id="msg" role="status"></span>
</form>
<!--status-->
<script>
const KEYS=['repro_on_request','repro_attempts','repro_eager','watch_on','dispatch_on','dispatch_rounds','dispatch_reviews_per_day','dispatch_rounds_per_day'];
let version=0;
const msg=document.getElementById('msg');
function say(t,c){msg.textContent=t;msg.className=c||''}
function fill(s){for(const k of KEYS){const el=document.getElementById(k);if(el.type==='checkbox')el.checked=!!s[k];else el.value=s[k]}}
async function load(){try{const r=await fetch('/api/settings');const j=await r.json();version=j.version;fill(j.settings);say('')}catch(e){say('Cannot reach the server.','err')}}
document.getElementById('f').addEventListener('submit',async e=>{
e.preventDefault();
const s={};for(const k of KEYS){const el=document.getElementById(k);s[k]=el.type==='checkbox'?el.checked:Number(el.value)}
try{
const r=await fetch('/api/settings',{method:'PUT',headers:{'Content-Type':'application/json','X-Review-Site':'1'},body:JSON.stringify({settings:s,if_version:version})});
const j=await r.json();
if(r.ok){version=j.version;say('Saved.','ok')}
else if(j.error&&j.error.code==='version_conflict'){await load();say('Changed elsewhere; reloaded. Review and save again.','err')}
else say((j.error&&j.error.message)||'Not saved.','err')
}catch(x){say('Cannot reach the server.','err')}
});
load();
</script></main></body></html>"#;

fn settings_page(conn: &Connection) -> Res {
    let status = format!("{}{}", backup::status_html(conn), watch::status_html(conn));
    let page = SETTINGS_PAGE.replace("<!--status-->", &status);
    Ok(Out { status: 200, body: page.into_bytes(), ctype: "text/html; charset=utf-8".into(), location: None, immutable: false, gzip: false })
}

fn hashed(path: &str) -> bool {
    let Some((stem, ext)) = path.rsplit_once('.') else { return false };
    if ext.is_empty() || ext == "gz" {
        return false;
    }
    let Some((name, hex)) = stem.rsplit_once('-') else { return false };
    !name.is_empty() && hex.len() == 16 && hex.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

fn accepts_gzip(value: Option<&str>) -> bool {
    value.is_some_and(|v| {
        v.split(',').any(|item| {
            let mut parts = item.split(';');
            parts.next().is_some_and(|t| t.trim().eq_ignore_ascii_case("gzip"))
                && !parts.any(|p| {
                    p.trim().to_ascii_lowercase().strip_prefix("q=").and_then(|q| q.trim().parse::<f32>().ok()) == Some(0.0)
                })
        })
    })
}

fn static_file(conn: &Connection, key: &str, path: &str, gzip_ok: bool) -> Res {
    let not_found = || ApiErr::new(404, "not_found", "file not found");
    if !file_ok(path) {
        return Err(not_found());
    }
    if hashed(path) {
        return asset(conn, path, gzip_ok);
    }
    let content: Option<Vec<u8>> = conn
        .query_row(
            "SELECT content FROM page_files WHERE key=?1 AND path=?2",
            params![key, path],
            |r| r.get(0),
        )
        .optional()?;
    content
        .map(|body| Out { status: 200, body, ctype: content_type(path).into(), location: None, immutable: false, gzip: false })
        .ok_or_else(not_found)
}

fn asset(conn: &Connection, path: &str, gzip_ok: bool) -> Res {
    if !hashed(path) || !file_ok(path) {
        return Err(ApiErr::new(404, "not_found", "file not found"));
    }
    let column = if gzip_ok { "gz" } else { "content" };
    let body: Vec<u8> = conn
        .query_row(&format!("SELECT {column} FROM assets WHERE path=?1"), [path], |r| r.get(0))
        .optional()?
        .ok_or_else(|| ApiErr::new(404, "not_found", "file not found"))?;
    Ok(Out { status: 200, body, ctype: content_type(path).into(), location: None, immutable: true, gzip: gzip_ok })
}

fn content_type(path: &str) -> &'static str {
    match path.rsplit_once('.').map(|(_, e)| e.to_ascii_lowercase()).as_deref() {
        Some("html") => "text/html; charset=utf-8",
        Some("json") => "application/json",
        Some("js") => "text/javascript; charset=utf-8",
        Some("css") => "text/css; charset=utf-8",
        Some("svg") => "image/svg+xml",
        Some("png") => "image/png",
        _ => "application/octet-stream",
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hashed_names_carry_sixteen_lowercase_hex_before_a_real_extension() {
        assert!(hashed("shiki-0123456789abcdef.js"));
        assert!(!hashed("shiki-0123456789abcde.js"));
        assert!(!hashed("shiki-0123456789abcdef0.js"));
        assert!(!hashed("shiki-0123456789ABCDEF.js"));
        assert!(!hashed("shiki-0123456789abcdef"));
        assert!(!hashed("shiki-0123456789abcdef.js.gz"));
        assert!(!hashed("-0123456789abcdef.js"));
    }

    #[test]
    fn gzip_is_accepted_by_token_unless_its_quality_is_zero() {
        assert!(accepts_gzip(Some("br, GZip;q=0.5")));
        assert!(!accepts_gzip(Some("gzip;q=0")));
        assert!(!accepts_gzip(Some("deflate")));
        assert!(!accepts_gzip(None));
    }

    #[test]
    fn a_page_is_archived_when_its_pull_request_closed_or_the_viewer_is_no_longer_asked() {
        let conn = Connection::open_in_memory().unwrap();
        conn.execute_batch(SCHEMA).unwrap();
        conn.execute_batch("ALTER TABLE watch_seen ADD COLUMN state TEXT; ALTER TABLE watch_seen ADD COLUMN requested TEXT;").unwrap();
        let cases = [
            ("merged_but_snapshot_open", "bob", json!({}), "closed", Some(r#"["me"]"#), Group::Archived),
            ("still_asked", "bob", json!({}), "open", Some(r#"["me"]"#), Group::Ready),
            ("no_longer_asked", "bob", json!({}), "open", Some(r#"["alice"]"#), Group::Archived),
            ("reviewed_then_dropped", "bob", json!({ "reviews": [{ "author": "me", "state": "COMMENTED" }] }), "open", Some(r#"[]"#), Group::Ready),
            ("pending_comments", "bob", json!({ "pending_review": { "comment_count": 2 } }), "open", Some(r#"[]"#), Group::Ready),
            ("unknown_assignment", "bob", json!({}), "open", None, Group::Ready),
            ("my_own_pull_request", "me", json!({}), "open", Some(r#"[]"#), Group::Mine),
        ];
        for (name, author, extra, state, requested, _) in &cases {
            let key = format!("o/r/{name}");
            conn.execute("INSERT INTO pages(key, created) VALUES (?1, 'now')", [&key]).unwrap();
            let mut snap = json!({ "viewer": "me", "pr_state": "OPEN" });
            snap.as_object_mut().unwrap().extend(extra.as_object().unwrap().clone());
            for (id, data) in [("meta", json!({ "pr": { "title": name, "author": author } })), ("snapshot", snap)] {
                let collection = if id == "meta" { "review" } else { "github" };
                conn.execute("INSERT INTO docs(key, collection, id, data, version) VALUES (?1, ?2, ?3, ?4, 1)", (&key, collection, id, data.to_string())).unwrap();
            }
            conn.execute("INSERT INTO watch_seen(key, updated_at, head_sha, state, requested) VALUES (?1, 't', 'h', ?2, ?3)", (&key, state, requested)).unwrap();
        }
        let Ok(rows) = dash_rows(&conn) else { panic!("dash_rows failed") };
        for (name, _, _, _, _, want) in cases {
            assert!(rows.iter().find(|r| r.title == name).unwrap().group() == want, "{name}");
        }
    }

    #[test]
    fn a_kept_page_stays_on_the_dashboard_until_its_pull_request_closes() {
        let conn = Connection::open_in_memory().unwrap();
        conn.execute_batch(SCHEMA).unwrap();
        conn.execute_batch("ALTER TABLE watch_seen ADD COLUMN state TEXT; ALTER TABLE watch_seen ADD COLUMN requested TEXT;").unwrap();
        let cases = [("kept_no_longer_asked", "open", true, Group::Ready), ("released", "open", false, Group::Archived), ("kept_but_merged", "closed", true, Group::Archived)];
        for (name, state, kept, _) in &cases {
            let key = format!("o/r/{name}");
            conn.execute("INSERT INTO pages(key, created) VALUES (?1, 'now')", [&key]).unwrap();
            let mut docs = vec![("review", "meta", json!({ "pr": { "title": name, "author": "bob" } })), ("github", "snapshot", json!({ "viewer": "me", "pr_state": "OPEN" }))];
            if *kept {
                docs.push(("dashboard", "keep", json!({ "keep": true })));
            }
            for (collection, id, data) in docs {
                conn.execute("INSERT INTO docs(key, collection, id, data, version) VALUES (?1, ?2, ?3, ?4, 1)", (&key, collection, id, data.to_string())).unwrap();
            }
            conn.execute("INSERT INTO watch_seen(key, updated_at, head_sha, state, requested) VALUES (?1, 't', 'h', ?2, '[\"alice\"]')", (&key, state)).unwrap();
        }
        let Ok(rows) = dash_rows(&conn) else { panic!("dash_rows failed") };
        let row = |name: &str| rows.iter().find(|r| r.title == name).unwrap();
        for (name, _, _, want) in cases {
            assert!(row(name).group() == want, "{name}");
        }
        let html = |name: &str| dash_item(row(name), 0.0);
        assert!(html("released").contains("</a><button class=\"keep\" type=\"button\" data-key=\"o/r/released\" aria-pressed=\"false\">Keep</button>"), "{}", html("released"));
        assert!(html("kept_no_longer_asked").contains("<button class=\"keep\" type=\"button\" data-key=\"o/r/kept_no_longer_asked\" aria-pressed=\"true\">Kept</button>"), "{}", html("kept_no_longer_asked"));
        assert!(!html("kept_but_merged").contains("class=\"keep\""));
    }

    #[test]
    fn dashboard_buckets_match_the_page_outcome_fixture() {
        let fixture: Value = serde_json::from_str(include_str!("../../lib/test/fixtures/outcome.json")).unwrap();
        let viewer = fixture["viewer"].as_str().unwrap();
        let conn = Connection::open_in_memory().unwrap();
        conn.execute_batch(SCHEMA).unwrap();
        let doc = |key: &str, collection: &str, id: &str, data: &Value| {
            conn.execute("INSERT INTO docs(key, collection, id, data, version) VALUES (?1, ?2, ?3, ?4, 1)", (key, collection, id, data.to_string())).unwrap();
        };
        let cases = fixture["cases"].as_array().unwrap();
        for (i, c) in cases.iter().enumerate() {
            let key = format!("o/r/{i}");
            conn.execute("INSERT INTO pages(key, created) VALUES (?1, 'now')", [&key]).unwrap();
            doc(&key, "review", "meta", &json!({ "pr": { "title": c["name"] } }));
            if c["no_viewer"] != json!(true) {
                doc(&key, "github", "snapshot", &json!({ "viewer": viewer }));
            }
            let id = c["finding"]["id"].as_str().unwrap();
            doc(&key, "findings", id, &c["finding"]);
            if let Some(gh) = c.get("gh") {
                doc(&key, "gh", id, gh);
            }
        }
        let Ok(rows) = dash_rows(&conn) else { panic!("dash_rows failed") };
        let got: Vec<(String, Value)> = cases
            .iter()
            .map(|c| {
                let name = c["name"].as_str().unwrap();
                let row = rows.iter().find(|r| r.title == name).unwrap();
                let bucket = row.counts.iter().position(|n| *n > 0).map_or(Value::Null, |i| json!(BUCKETS[i]));
                (name.to_string(), bucket)
            })
            .collect();
        let want: Vec<(String, Value)> = cases.iter().map(|c| (c["name"].as_str().unwrap().to_string(), c["expect"].clone())).collect();
        assert_eq!(want, got);
    }

    #[test]
    fn dashboard_read_counts_match_the_page_read_fixture() {
        let fixture: Value = serde_json::from_str(include_str!("../../lib/test/fixtures/read.json")).unwrap();
        let name = |c: &Value| c["name"].as_str().unwrap().to_string();
        let files = fixture["files"].as_array().unwrap();
        assert_eq!(files.iter().map(|f| (name(f), f["expect_id"].as_str().unwrap().to_string())).collect::<Vec<_>>(), files.iter().map(|f| (name(f), viewed_id(f))).collect::<Vec<_>>());
        let paths = fixture["generated"].as_array().unwrap();
        let path = |g: &Value| g["path"].as_str().unwrap().to_string();
        assert_eq!(paths.iter().map(|g| (path(g), g["expect"].as_bool().unwrap())).collect::<Vec<_>>(), paths.iter().map(|g| (path(g), generated(&path(g)))).collect::<Vec<_>>());
        for pr in fixture["prs"].as_array().unwrap() {
            let viewed = pr["viewed"].as_array().unwrap().iter().map(|v| v.as_str().unwrap().to_string()).collect();
            let per: Vec<Value> = pr["commits"].as_array().unwrap().iter().map(|c| commit_read(c, &viewed)).map(|(seen, total)| json!({ "seen": seen, "total": total })).collect();
            let (read, total) = commits_read(pr, &viewed);
            assert_eq!((name(pr), pr["expect_commits"].clone(), pr["expect"].clone()), (name(pr), json!(per), json!({ "read": read, "total": total })));
        }
    }

    #[test]
    fn ready_rows_show_commits_read_and_own_rows_do_not() {
        let conn = Connection::open_in_memory().unwrap();
        conn.execute_batch(SCHEMA).unwrap();
        let file = |path: &str| json!({ "path": path, "patch": format!("@@ -1 +1 @@\n+{path}") });
        let data = json!({ "commits": [
            { "files": [file("app/a.rb"), file("Gemfile.lock")] },
            { "files": [file("app/b.rb")] },
            { "files": [file("app/c.rb")] },
            { "files": [file("yarn.lock")] },
        ] });
        for (key, author) in [("o/r/1", "someone"), ("o/r/2", "me")] {
            conn.execute("INSERT INTO pages(key, created) VALUES (?1, 'now')", [key]).unwrap();
            conn.execute("INSERT INTO page_files(key, path, content) VALUES (?1, 'review-data.json', ?2)", (key, data.to_string().into_bytes())).unwrap();
            let doc = |collection: &str, id: &str, data: Value| {
                conn.execute("INSERT INTO docs(key, collection, id, data, version) VALUES (?1, ?2, ?3, ?4, 1)", (key, collection, id, data.to_string())).unwrap();
            };
            doc("review", "meta", json!({ "pr": { "title": key, "author": author } }));
            doc("github", "snapshot", json!({ "viewer": "me", "pr_state": "OPEN" }));
            for path in ["app/a.rb", "app/b.rb"] {
                doc("viewed", &viewed_id(&file(path)), json!({ "path": path }));
            }
        }
        let Ok(rows) = dash_rows(&conn) else { panic!("dash_rows failed") };
        let html = |key: &str| dash_item(rows.iter().find(|r| r.key == key).unwrap(), 0.0);
        assert!(html("o/r/1").contains("<span class=\"ychip part\">"), "{}", html("o/r/1"));
        assert!(html("o/r/1").contains("2/3<span class=\"sr\"> commits read</span>"), "{}", html("o/r/1"));
        assert!(!html("o/r/2").contains("ychip"), "{}", html("o/r/2"));
    }

    #[test]
    fn ages_read_in_the_largest_whole_unit() {
        let labels: Vec<String> = [None, Some(-5.0), Some(59.0), Some(60.0), Some(3599.0), Some(3600.0), Some(86399.0), Some(86400.0 * 3.5)].into_iter().map(age_label).collect();
        assert_eq!(labels, ["", "now", "now", "1m", "59m", "1h", "23h", "3d"]);
    }

    fn dash_conn(pages: &[(&str, &str)]) -> Connection {
        let conn = Connection::open_in_memory().unwrap();
        conn.execute_batch(SCHEMA).unwrap();
        for (key, title) in pages {
            conn.execute("INSERT INTO pages(key, created) VALUES (?1, 'now')", [key]).unwrap();
            conn.execute("INSERT INTO docs(key, collection, id, data, version) VALUES (?1, 'review', 'meta', ?2, 1)", (key, json!({ "pr": { "title": title, "author": "al" } }).to_string())).unwrap();
        }
        conn
    }

    fn dash_html(conn: &Connection, query: &str) -> String {
        let Ok(out) = dashboard(conn, query) else { panic!("dashboard failed") };
        String::from_utf8(out.body).unwrap()
    }

    #[test]
    fn repeated_query_params_are_all_read() {
        assert_eq!(query_params("repo=a/b&q=x&repo=c%2Fd&repo", "repo"), ["a/b", "c%2Fd", ""]);
        assert_eq!(query_param("repo=a/b&repo=c/d", "repo").as_deref(), Some("a/b"));
    }

    #[test]
    fn a_repo_selection_reads_repositories_and_org_wildcards_and_ignores_malformed_values() {
        let sel = repo_selection("repo=Acme/Shop&repo=labs%2F*&repo=acme/shop&q=x&repo=&repo=acme&repo=a/b/c&repo=*/x&repo=a/*b&repo=a/%3Cb%3E&repo=%2F&repo=a/..&repo=+other/site+");
        assert_eq!(sel, ["acme/shop", "labs/*", "other/site"]);
    }

    #[test]
    fn a_selection_matches_repositories_whatever_their_case() {
        let sel = repo_selection("repo=acme/shop&repo=LABS/*");
        assert!(in_selection(&sel, "Acme/Shop") && in_selection(&sel, "labs/sandbox") && in_selection(&sel, "Labs/Other"));
        assert!(!in_selection(&sel, "acme/api") && !in_selection(&sel, "labsx/y") && !in_selection(&sel, "acme/shopping"));
        assert!(in_selection(&[], "acme/api"));
    }

    #[test]
    fn repo_options_group_repositories_by_organization_with_their_review_counts() {
        let keys = ["acme/shop/1", "acme/shop/2", "acme/api/3", "Labs/sandbox/4", "acme/shop/5", "other/site/6"];
        let want = [
            ("acme".to_string(), vec![("acme/api".to_string(), 1), ("acme/shop".to_string(), 3)]),
            ("Labs".to_string(), vec![("Labs/sandbox".to_string(), 1)]),
            ("other".to_string(), vec![("other/site".to_string(), 1)]),
        ];
        assert_eq!(repo_options(keys.into_iter()), want);
    }

    #[test]
    fn the_dashboard_shows_only_the_selected_repositories_and_search_narrows_within_them() {
        let keys = ["acme/shop/1", "acme/api/2", "labs/sandbox/3", "other/site/4", "other/blog/5"];
        let conn = dash_conn(&[(keys[0], "Fix totals"), (keys[1], "Fix pages"), (keys[2], "Fix rounding"), (keys[3], "Footer"), (keys[4], "Blog")]);
        let shown = |query: &str| {
            let html = dash_html(&conn, query);
            keys.into_iter().filter(|k| html.contains(&format!("href=\"/r/{k}/\""))).collect::<Vec<_>>()
        };
        assert_eq!(shown(""), keys);
        assert_eq!(shown("repo=acme/shop&repo=labs/*"), ["acme/shop/1", "labs/sandbox/3"]);
        assert_eq!(shown("repo=ACME/*"), ["acme/shop/1", "acme/api/2"]);
        assert_eq!(shown("repo=acme/*&q=pages"), ["acme/api/2"]);
        assert_eq!(shown("repo=nope&repo=a/b/c"), keys);
        let html = dash_html(&conn, "repo=acme/shop&repo=acme/api&repo=other/site&q=fix");
        assert!(html.contains("Showing 2 of 5"), "{html}");
        assert!(html.contains("<span class=\"fchip\">acme<a href=\"/?q=fix&amp;repo=other/site\" aria-label=\"Remove acme\">×</a></span>"), "{html}");
        assert!(html.contains("<span class=\"fchip\">other/site<a href=\"/?q=fix&amp;repo=acme/*\" aria-label=\"Remove other/site\">×</a></span>"), "{html}");
        assert!(!html.contains(">acme/shop<a"), "{html}");
        assert!(html.contains("<input type=\"hidden\" name=\"repo\" value=\"acme/*\"><input type=\"hidden\" name=\"repo\" value=\"other/site\">"), "{html}");
        assert!(html.contains("<a class=\"clear\" href=\"/?repo=acme/*&amp;repo=other/site\">Clear</a>"), "{html}");
        assert!(html.contains("<a class=\"rclear\" href=\"/?q=fix\">Clear</a>"), "{html}");
        assert!(html.contains("<summary class=\"rbtn\">Repositories<span class=\"rn\">3</span>"), "{html}");
        let plain = dash_html(&conn, "");
        assert!(plain.contains("<summary class=\"rbtn\">Repositories</summary>") && plain.contains("<div class=\"fchips\" id=\"chips\"></div>"), "{plain}");
    }

    #[test]
    fn the_dashboard_hides_other_pages_while_filtered() {
        let conn = dash_conn(&[("acme/shop/1", "Fix totals")]);
        conn.execute("INSERT INTO pages(key, created) VALUES ('team/x/1', 'now')", []).unwrap();
        conn.execute("INSERT INTO docs(key, collection, id, data, version) VALUES ('team/x/1', 'dashboard', 'entry', ?1, 1)", [json!({ "section": "Stacks", "title": "A stack" }).to_string()]).unwrap();
        assert!(dash_html(&conn, "").contains("A stack"));
        assert!(!dash_html(&conn, "repo=acme/shop").contains("A stack"));
    }

    #[test]
    fn an_empty_selection_says_so_and_clears_back_to_the_search() {
        let conn = dash_conn(&[("acme/shop/1", "Fix totals")]);
        let html = dash_html(&conn, "repo=gone/repo&q=x");
        assert!(html.contains("<p class=\"empty\">No reviews in the selected repositories. <a href=\"/?q=x\">Clear</a></p>"), "{html}");
        assert!(!html.contains("No reviews match"), "{html}");
        assert!(html.contains("<span class=\"fchip\">gone/repo<a href=\"/?q=x\" aria-label=\"Remove gone/repo\">×</a></span>"), "{html}");
    }

    #[test]
    fn the_repository_menu_lists_every_repository_with_its_count_and_ticks_the_selection() {
        let conn = dash_conn(&[("acme/shop/1", "a"), ("acme/shop/2", "b"), ("acme/api/3", "c"), ("labs/sandbox/4", "d")]);
        let html = dash_html(&conn, "repo=acme/shop&q=fix");
        assert!(html.contains("<input type=\"hidden\" name=\"q\" value=\"fix\">"), "{html}");
        assert!(html.contains("<div class=\"prow org\"><label><input type=\"checkbox\" name=\"repo\" value=\"acme/*\" data-org=\"acme\" data-some><span class=\"nm\">acme</span></label><span class=\"ct\">3</span><a class=\"only\" href=\"/?q=fix&amp;repo=acme/*\">only</a></div>"), "{html}");
        assert!(html.contains("<div class=\"prow\"><label><input type=\"checkbox\" name=\"repo\" value=\"acme/shop\" data-in=\"acme\" checked><span class=\"nm\">shop</span></label><span class=\"ct\">2</span><a class=\"only\" href=\"/?q=fix&amp;repo=acme/shop\">only</a></div>"), "{html}");
        assert!(html.contains("value=\"acme/api\" data-in=\"acme\"><span class=\"nm\">api</span>"), "{html}");
        assert!(html.contains("value=\"labs/*\" data-org=\"labs\"><span class=\"nm\">labs</span></label><span class=\"ct\">1</span>"), "{html}");
        let full = dash_html(&conn, "repo=acme/shop&repo=acme/api");
        assert!(full.contains("value=\"acme/*\" data-org=\"acme\" checked>") && full.contains("value=\"acme/api\" data-in=\"acme\" checked>"), "{full}");
    }
}
