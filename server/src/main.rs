mod backup;
mod watch;

use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Map, Value};
use std::io::{Cursor, Read};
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
}

impl Out {
    fn json(status: u16, v: Value) -> Out {
        Out { status, body: v.to_string().into_bytes(), ctype: "application/json".into(), location: None }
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
        Some(unsafe { TcpListener::from_raw_fd(3) })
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
        vec![h("Content-Type", &out.ctype), h("Cache-Control", "no-store")],
        Cursor::new(out.body.clone()),
        Some(out.body.len()),
        None,
    );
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

fn route(req: &Request, conn: &Connection, body: &[u8]) -> Res {
    let url = req.url().to_string();
    let (path, query) = url.split_once('?').unwrap_or((&url, ""));
    let segs: Vec<&str> = path.split('/').collect();
    let method = req.method();
    let not_found = || ApiErr::new(404, "not_found", "not found");
    match (method, segs.as_slice()) {
        (Method::Get, ["", "healthz"]) => Ok(Out { status: 200, body: b"ok".to_vec(), ctype: "text/plain".into(), location: None }),
        (Method::Get, ["", ""]) => dashboard(conn),
        (Method::Get, ["", "settings"]) => settings_page(conn),
        (Method::Get, ["", "api", "settings"]) => get_settings(conn),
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
                [] => Ok(Out { status: 301, body: Vec::new(), ctype: "text/plain".into(), location: Some(format!("{path}/")) }),
                [""] => static_file(conn, &key, "index.html"),
                [file] => static_file(conn, &key, file),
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
            conn.execute(
                "INSERT INTO page_files(key, path, content) VALUES(?1, ?2, ?3)",
                params![key, path, content.as_str().unwrap_or("").as_bytes()],
            )?;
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

struct DashRow {
    key: String,
    number: String,
    title: String,
    author: String,
    state: String,
    built_at: String,
    findings: i64,
    pending: i64,
    parked: i64,
    head_moved: bool,
}

impl DashRow {
    fn closed(&self) -> bool {
        self.state == "MERGED" || self.state == "CLOSED"
    }

    fn archived(&self) -> bool {
        self.closed() && self.parked == 0
    }
}

fn dash_rows(conn: &Connection) -> Result<Vec<DashRow>, ApiErr> {
    let mut st = conn.prepare(
        "SELECT p.key, m.data, s.data,
                (SELECT COUNT(*) FROM docs f WHERE f.key=p.key AND f.collection='findings'
                   AND COALESCE(json_extract(f.data, '$.decision'), '') != 'dropped'),
                (SELECT COUNT(*) FROM docs f WHERE f.key=p.key AND f.collection='findings'
                   AND json_extract(f.data, '$.parked') = 1
                   AND COALESCE(json_extract(f.data, '$.decision'), '') != 'dropped')
         FROM pages p
         JOIN docs m ON m.key=p.key AND m.collection='review' AND m.id='meta'
         LEFT JOIN docs s ON s.key=p.key AND s.collection='github' AND s.id='snapshot'
         WHERE p.key LIKE '%/%/%'",
    )?;
    let rows = st.query_map([], |r| {
        Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?, r.get::<_, Option<String>>(2)?, r.get::<_, i64>(3)?, r.get::<_, i64>(4)?))
    })?;
    let mut out = Vec::new();
    for row in rows {
        let (key, meta, snap, findings, parked) = row?;
        let meta = parse_data(&meta);
        let snap = snap.map(|s| parse_data(&s)).unwrap_or(Value::Null);
        let text = |v: &Value, path: &str| v.pointer(path).and_then(Value::as_str).unwrap_or("").to_string();
        let built_head = text(&meta, "/pr/head_sha");
        let snap_head = text(&snap, "/head_sha");
        out.push(DashRow {
            number: key.rsplit('/').next().unwrap_or("").to_string(),
            title: text(&meta, "/pr/title"),
            author: text(&meta, "/pr/author"),
            state: text(&snap, "/pr_state"),
            built_at: text(&meta, "/built_at"),
            findings,
            parked,
            pending: snap.pointer("/pending_review/comment_count").and_then(Value::as_i64).unwrap_or(0),
            head_moved: !built_head.is_empty() && !snap_head.is_empty() && built_head != snap_head,
            key,
        });
    }
    out.sort_by(|a, b| {
        a.archived().cmp(&b.archived()).then_with(|| b.built_at.cmp(&a.built_at))
    });
    Ok(out)
}

const DASH_CSS: &str = "
:root{--bg:#fff;--fg:#1d2127;--muted:#667085;--line:#e4e7ec;--accent:#175cd3;--warn:#b54708}
@media(prefers-color-scheme:dark){:root{--bg:#14171c;--fg:#e6e8ec;--muted:#98a2b3;--line:#2a2f37;--accent:#84adff;--warn:#fec84b}}
body{margin:0;background:var(--bg);color:var(--fg);font:15px/1.5 system-ui,sans-serif}
main{max-width:960px;margin:0 auto;padding:24px 16px}
h1{font-size:20px;margin:0 0 4px}
p.sub{color:var(--muted);margin:0 0 20px}
ul{list-style:none;margin:0;padding:0}
li{padding:12px 0;border-top:1px solid var(--line)}
details.archived{margin-top:20px;border-top:1px solid var(--line)}
details.archived summary{cursor:pointer;color:var(--muted);padding:12px 0}
a{color:var(--accent);text-decoration:none}
a:hover{text-decoration:underline}
h2{font-size:17px;margin:32px 0 4px}
h3{font-size:15px;margin:20px 0 4px}
.t{font-weight:600}
.m{color:var(--muted);font-size:13px}
.w{color:var(--warn)}
";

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
        out.push_str(&format!("<h2>{}</h2>", html_escape(section)));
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
    }
    Ok(out)
}

fn dashboard(conn: &Connection) -> Res {
    let rows = dash_rows(conn)?;
    let mut body = String::new();
    let mut archived = String::new();
    let mut archived_count = 0;
    for r in &rows {
        let mut meta = vec![format!("#{}", html_escape(&r.number))];
        if !r.author.is_empty() {
            meta.push(html_escape(&r.author));
        }
        if !r.state.is_empty() {
            meta.push(html_escape(&r.state.to_lowercase()));
        }
        meta.push(format!("{} findings", r.findings));
        if r.pending > 0 {
            meta.push(format!("{} pending comments", r.pending));
        }
        meta.push(format!("built {}", html_escape(&r.built_at)));
        let moved = if r.head_moved && !r.closed() { " <span class=\"w\">· head moved since this review</span>" } else { "" };
        let parked = if r.parked > 0 {
            format!(" <span class=\"w\">· {} parked {} to look at</span>", r.parked, if r.parked == 1 { "comment" } else { "comments" })
        } else {
            String::new()
        };
        let title = if r.title.is_empty() { format!("PR {}", html_escape(&r.number)) } else { html_escape(&r.title) };
        let item = format!(
            "<li><div class=\"t\"><a href=\"/r/{}/\">{}</a></div><div class=\"m\">{}{}{} · <a href=\"https://github.com/{}/pull/{}\">GitHub</a></div></li>",
            html_escape(&r.key),
            title,
            meta.join(" · "),
            moved,
            parked,
            html_escape(r.key.rsplit_once('/').map_or("", |(repo, _)| repo)),
            html_escape(&r.number),
        );
        if r.archived() {
            archived.push_str(&item);
            archived_count += 1;
        } else {
            body.push_str(&item);
        }
    }
    if rows.is_empty() {
        body.push_str("<li class=\"m\">No review pages yet.</li>");
    } else if body.is_empty() {
        body.push_str("<li class=\"m\">No open review pages.</li>");
    }
    let archived = if archived.is_empty() {
        String::new()
    } else {
        format!("<details class=\"archived\"><summary>Archived ({archived_count})</summary><ul>{archived}</ul></details>")
    };
    let commits = entry_sections(conn)?;
    let page = format!(
        "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><title>PR Reviews</title><style>{DASH_CSS}</style></head><body><main><h1>PR reviews</h1><p class=\"sub\">Latest review page for each pull request. Merged and closed ones are archived below, unless they still have parked comments.</p><ul>{body}</ul>{archived}{commits}<p class=\"sub\"><a href=\"/settings\">Settings</a></p></main></body></html>"
    );
    Ok(Out { status: 200, body: page.into_bytes(), ctype: "text/html; charset=utf-8".into(), location: None })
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
    Ok(Out { status: 200, body: page.into_bytes(), ctype: "text/html; charset=utf-8".into(), location: None })
}

fn static_file(conn: &Connection, key: &str, path: &str) -> Res {
    let not_found = || ApiErr::new(404, "not_found", "file not found");
    if !file_ok(path) {
        return Err(not_found());
    }
    let content: Option<Vec<u8>> = conn
        .query_row(
            "SELECT content FROM page_files WHERE key=?1 AND path=?2",
            params![key, path],
            |r| r.get(0),
        )
        .optional()?;
    let ctype = match path.rsplit_once('.').map(|(_, e)| e.to_ascii_lowercase()).as_deref() {
        Some("html") => "text/html; charset=utf-8",
        Some("json") => "application/json",
        Some("js") => "text/javascript; charset=utf-8",
        Some("css") => "text/css; charset=utf-8",
        Some("svg") => "image/svg+xml",
        Some("png") => "image/png",
        _ => "application/octet-stream",
    };
    content
        .map(|body| Out { status: 200, body, ctype: ctype.into(), location: None })
        .ok_or_else(not_found)
}
