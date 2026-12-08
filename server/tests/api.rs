use serde_json::{json, Value};
use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::process::{Child, Command, Stdio};
use std::time::Duration;

const HOST: &str = "reviews.test";
const PAGE: &str = "/api/octo/repo/7";

struct Srv {
    child: Child,
    port: u16,
    dir: std::path::PathBuf,
}

impl Drop for Srv {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
        let _ = std::fs::remove_dir_all(&self.dir);
    }
}

struct Resp {
    status: u16,
    head: String,
    body: String,
    bytes: Vec<u8>,
}

impl Resp {
    fn json(&self) -> Value {
        serde_json::from_str(&self.body).unwrap_or_else(|_| panic!("not json: {}", self.body))
    }
    fn header(&self, name: &str) -> Option<String> {
        let prefix = format!("{}:", name.to_ascii_lowercase());
        self.head
            .lines()
            .find(|l| l.to_ascii_lowercase().starts_with(&prefix))
            .map(|l| l.split_once(':').unwrap().1.trim().to_string())
    }
}

static SPAWNING: std::sync::Mutex<Vec<u16>> = std::sync::Mutex::new(Vec::new());

fn free_port() -> u16 {
    let mut handed_out = SPAWNING.lock().unwrap_or_else(|e| e.into_inner());
    loop {
        let port = TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
        if !handed_out.contains(&port) {
            handed_out.push(port);
            return port;
        }
    }
}

trait Serialized {
    fn spawn_serialized(&mut self) -> std::io::Result<Child>;
    fn output_serialized(&mut self) -> std::io::Result<std::process::Output>;
}

impl Serialized for Command {
    fn spawn_serialized(&mut self) -> std::io::Result<Child> {
        let _guard = SPAWNING.lock().unwrap_or_else(|e| e.into_inner());
        self.spawn()
    }

    fn output_serialized(&mut self) -> std::io::Result<std::process::Output> {
        self.stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::piped());
        self.spawn_serialized()?.wait_with_output()
    }
}

fn start() -> Srv {
    let port = free_port();
    let dir = std::env::temp_dir().join(format!("review-site-test-{}-{port}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let child = Command::new(env!("CARGO_BIN_EXE_review-site"))
        .args(["--bind", &format!("127.0.0.1:{port}"), "--db"])
        .arg(dir.join("t.sqlite3"))
        .args(["--allow-host", HOST, "--threads", "2"])
        .stderr(Stdio::null())
        .spawn_serialized()
        .unwrap();
    let srv = Srv { child, port, dir };
    for _ in 0..100 {
        if TcpStream::connect(("127.0.0.1", port)).is_ok() {
            return srv;
        }
        std::thread::sleep(Duration::from_millis(50));
    }
    panic!("server did not start");
}

fn raw(s: &Srv, method: &str, path: &str, headers: &[(&str, &str)], body: &str) -> Resp {
    let mut c = TcpStream::connect(("127.0.0.1", s.port)).unwrap();
    let mut req = format!("{method} {path} HTTP/1.1\r\nConnection: close\r\n");
    for (k, v) in headers {
        req += &format!("{k}: {v}\r\n");
    }
    req += &format!("Content-Length: {}\r\n\r\n{body}", body.len());
    c.write_all(req.as_bytes()).unwrap();
    let mut buf = Vec::new();
    c.read_to_end(&mut buf).unwrap();
    let split = buf.windows(4).position(|w| w == b"\r\n\r\n").unwrap();
    let head = String::from_utf8_lossy(&buf[..split]).to_string();
    let bytes = buf[split + 4..].to_vec();
    let status = head.split(' ').nth(1).unwrap().parse().unwrap();
    Resp { status, head, body: String::from_utf8_lossy(&bytes).to_string(), bytes }
}

fn get(s: &Srv, path: &str) -> Resp {
    raw(s, "GET", path, &[("Host", HOST)], "")
}

fn send(s: &Srv, method: &str, path: &str, body: Value) -> Resp {
    raw(
        s,
        method,
        path,
        &[("Host", HOST), ("Content-Type", "application/json; charset=utf-8"), ("X-Review-Site", "1")],
        &body.to_string(),
    )
}

fn write(s: &Srv, ops: Value) -> Resp {
    send(s, "POST", &format!("{PAGE}/write"), json!({ "ops": ops }))
}

fn make_page(s: &Srv) {
    let r = send(s, "PUT", &format!("{PAGE}/page"), json!({ "files": { "index.html": "<h1>hi</h1>" } }));
    assert_eq!(r.status, 201, "{}", r.body);
}

fn code(r: &Resp) -> String {
    r.json()["error"]["code"].as_str().unwrap().to_string()
}

#[test]
fn unspecified_bind_refused() {
    for ip in ["0.0.0.0:4999", "[::]:4999"] {
        let out = Command::new(env!("CARGO_BIN_EXE_review-site"))
            .args(["--bind", ip, "--db", "/nonexistent/x.sqlite3", "--allow-host", HOST])
            .output_serialized()
            .unwrap();
        assert_eq!(out.status.code(), Some(2));
        assert!(!out.stderr.is_empty());
    }
}

fn seed_watch_off(dir: &std::path::Path) {
    let c = rusqlite::Connection::open(dir.join("t.sqlite3")).unwrap();
    c.execute_batch(
        "CREATE TABLE IF NOT EXISTS settings(id INTEGER PRIMARY KEY CHECK(id=1), data TEXT NOT NULL, version INTEGER NOT NULL);
         INSERT INTO settings VALUES(1, '{\"watch_on\":false}', 1)",
    )
    .unwrap();
}

fn spawn_with(extra: &[&str]) -> (Child, u16, std::path::PathBuf) {
    spawn_seeded(extra, false)
}

fn spawn_seeded(extra: &[&str], watch_off: bool) -> (Child, u16, std::path::PathBuf) {
    let (child, port, dir) = spawn_unprobed(extra, watch_off);
    for _ in 0..100 {
        if TcpStream::connect(("127.0.0.1", port)).is_ok() {
            return (child, port, dir);
        }
        std::thread::sleep(Duration::from_millis(50));
    }
    panic!("server did not start");
}

fn spawn_unprobed(extra: &[&str], watch_off: bool) -> (Child, u16, std::path::PathBuf) {
    let port = free_port();
    let dir = std::env::temp_dir().join(format!("review-site-test-{}-{port}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    if watch_off {
        seed_watch_off(&dir);
    }
    let child = Command::new(env!("CARGO_BIN_EXE_review-site"))
        .args(["--bind", &format!("127.0.0.1:{port}"), "--db"])
        .arg(dir.join("t.sqlite3"))
        .args(["--allow-host", HOST])
        .args(extra)
        .stderr(Stdio::null())
        .spawn_serialized()
        .unwrap();
    (child, port, dir)
}

fn wait_exit(child: &mut Child, secs: u64) -> Option<std::process::ExitStatus> {
    for _ in 0..secs * 20 {
        if let Some(st) = child.try_wait().unwrap() {
            return Some(st);
        }
        std::thread::sleep(Duration::from_millis(50));
    }
    None
}

#[test]
fn idle_exit_stops_the_server_after_a_quiet_period() {
    let (mut child, _port, dir) = spawn_seeded(&["--idle-exit", "1"], true);
    let st = wait_exit(&mut child, 6);
    let _ = child.kill();
    let _ = std::fs::remove_dir_all(&dir);
    assert_eq!(st.and_then(|s| s.code()), Some(0), "the server should exit 0 after 1 idle second");
}

#[test]
fn a_request_resets_the_idle_clock() {
    let (mut child, port, dir) = spawn_seeded(&["--idle-exit", "2"], true);
    for _ in 0..5 {
        std::thread::sleep(Duration::from_millis(800));
        let mut c = TcpStream::connect(("127.0.0.1", port)).expect("server still up");
        c.write_all(format!("GET /healthz HTTP/1.1\r\nHost: {HOST}\r\nConnection: close\r\n\r\n").as_bytes()).unwrap();
        let mut buf = Vec::new();
        c.read_to_end(&mut buf).unwrap();
        assert!(String::from_utf8_lossy(&buf).contains("200"));
    }
    assert!(child.try_wait().unwrap().is_none(), "still running after 4 s of requests");
    let st = wait_exit(&mut child, 8);
    let _ = child.kill();
    let _ = std::fs::remove_dir_all(&dir);
    assert_eq!(st.and_then(|s| s.code()), Some(0));
}

#[test]
fn without_idle_exit_the_server_keeps_running() {
    let (mut child, _port, dir) = spawn_with(&[]);
    std::thread::sleep(Duration::from_millis(2500));
    let running = child.try_wait().unwrap().is_none();
    let _ = child.kill();
    let _ = std::fs::remove_dir_all(&dir);
    assert!(running);
}

#[test]
fn a_bad_idle_exit_is_a_usage_error() {
    for v in ["0", "abc"] {
        let out = Command::new(env!("CARGO_BIN_EXE_review-site"))
            .args(["--bind", "127.0.0.1:4998", "--db", "/nonexistent/x.sqlite3", "--allow-host", HOST, "--idle-exit", v])
            .output_serialized()
            .unwrap();
        assert_eq!(out.status.code(), Some(2), "--idle-exit {v}");
    }
}

fn thread_count(extra: &[&str]) -> u32 {
    let (mut child, _port, dir) = spawn_unprobed(extra, false);
    let (mut last, mut steady) = (0, 0);
    for _ in 0..200 {
        std::thread::sleep(Duration::from_millis(50));
        let now = threads_of(child.id()).unwrap_or(0);
        steady = if now > 1 && now == last { steady + 1 } else { 0 };
        last = now;
        if steady >= 8 {
            break;
        }
    }
    let _ = child.kill();
    let _ = child.wait();
    let _ = std::fs::remove_dir_all(&dir);
    assert!(steady >= 8, "the thread count of the server process never settled");
    last
}

fn threads_of(pid: u32) -> Option<u32> {
    if cfg!(target_os = "linux") {
        let status = std::fs::read_to_string(format!("/proc/{pid}/status")).ok()?;
        status.lines().find_map(|l| l.strip_prefix("Threads:")).and_then(|v| v.trim().parse().ok())
    } else {
        let out = Command::new("ps").args(["-M", "-p", &pid.to_string()]).output_serialized().ok()?;
        let rows = String::from_utf8_lossy(&out.stdout).lines().count() as u32;
        rows.checked_sub(1).filter(|n| *n > 0)
    }
}

#[test]
fn the_default_is_one_worker_thread() {
    let default = thread_count(&[]);
    assert_eq!(default, thread_count(&["--threads", "1"]));
    assert!(default < thread_count(&["--threads", "4"]));
}

#[test]
fn bad_host_forbidden() {
    let s = start();
    let r = raw(&s, "GET", "/healthz", &[("Host", "evil.example")], "");
    assert_eq!(r.status, 403);
    assert_eq!(code(&r), "bad_host");
    assert_eq!(get(&s, "/healthz").status, 200);
    assert_eq!(get(&s, "/healthz").body, "ok");
}

#[test]
fn request_protection() {
    let s = start();
    make_page(&s);
    let url = format!("{PAGE}/write");
    let body = json!({ "ops": [{ "op": "set", "collection": "c", "id": "a", "data": {} }] }).to_string();
    let cases: Vec<Vec<(&str, &str)>> = vec![
        vec![("Host", HOST), ("Content-Type", "application/json")],
        vec![("Host", HOST), ("X-Review-Site", "1")],
        vec![("Host", HOST), ("Content-Type", "text/plain"), ("X-Review-Site", "1")],
        vec![("Host", HOST), ("Content-Type", "application/json"), ("X-Review-Site", "1"), ("Origin", "http://evil.example")],
    ];
    for h in cases {
        let r = raw(&s, "POST", &url, &h, &body);
        assert_eq!(r.status, 403);
        assert_eq!(code(&r), "bad_request_origin");
    }
    let ok = raw(
        &s,
        "POST",
        &url,
        &[("Host", HOST), ("Content-Type", "application/json"), ("X-Review-Site", "1"), ("Origin", "https://reviews.test")],
        &body,
    );
    assert_eq!(ok.status, 200, "{}", ok.body);
    assert!(ok.header("Access-Control-Allow-Origin").is_none());
    assert_eq!(ok.header("Cache-Control").as_deref(), Some("no-store"));
    assert_eq!(get(&s, &format!("{PAGE}/docs")).json()["docs"].as_array().unwrap().len(), 1);
    let o = raw(&s, "OPTIONS", &url, &[("Host", HOST)], "");
    assert_eq!(o.status, 405);
    assert!(o.header("Access-Control-Allow-Methods").is_none());
}

#[test]
fn page_create_conflict_replace() {
    let s = start();
    assert_eq!(get(&s, &format!("{PAGE}/page")).status, 404);
    let url = format!("{PAGE}/page");
    assert_eq!(send(&s, "PUT", &url, json!({ "files": { "a.js": "x" } })).status, 400);
    make_page(&s);
    let r = get(&s, &url);
    assert_eq!(r.status, 200);
    assert_eq!(r.json()["key"], "octo/repo/7");
    assert_eq!(r.json()["files"], json!(["index.html"]));
    let dup = send(&s, "PUT", &url, json!({ "files": { "index.html": "x" } }));
    assert_eq!((dup.status, code(&dup).as_str()), (409, "exists"));
    assert_eq!(write(&s, json!([{ "op": "set", "collection": "c", "id": "a", "data": { "n": 1 } }])).status, 200);
    let rep = send(&s, "PUT", &url, json!({ "files": { "index.html": "new", "app.js": "1" }, "replace": true }));
    assert_eq!(rep.status, 200);
    assert_eq!(rep.json()["files"], json!(["app.js", "index.html"]));
    assert_eq!(get(&s, "/r/octo/repo/7/").body, "new");
    assert_eq!(get(&s, &format!("{PAGE}/doc/c/a")).status, 200);
}

#[test]
fn write_to_missing_page() {
    let s = start();
    let r = write(&s, json!([{ "op": "set", "collection": "c", "id": "a", "data": {} }]));
    assert_eq!((r.status, code(&r).as_str()), (404, "no_page"));
}

#[test]
fn doc_op_semantics() {
    let s = start();
    make_page(&s);
    let r = write(&s, json!([{ "op": "set", "collection": "c", "id": "a", "data": { "x": 1, "y": 2 } }]));
    assert_eq!(r.status, 200);
    assert_eq!(r.json()["results"][0]["version"], 1);
    let r = write(&s, json!([{ "op": "update", "collection": "c", "id": "a", "data": { "y": 3, "z": 4 } }]));
    assert_eq!(r.json()["results"][0]["version"], 2);
    let d = get(&s, &format!("{PAGE}/doc/c/a")).json();
    assert_eq!(d, json!({ "id": "a", "data": { "x": 1, "y": 3, "z": 4 }, "version": 2 }));
    let r = write(&s, json!([{ "op": "set", "collection": "c", "id": "a", "data": { "only": true } }]));
    assert_eq!(r.json()["results"][0]["version"], 3);
    assert_eq!(get(&s, &format!("{PAGE}/doc/c/a")).json()["data"], json!({ "only": true }));

    let r = write(&s, json!([{ "op": "update", "collection": "c", "id": "nope", "data": {} }]));
    assert_eq!((r.status, code(&r).as_str()), (404, "not_found"));
    let r = write(&s, json!([{ "op": "create", "collection": "c", "id": "a", "data": {} }]));
    assert_eq!((r.status, code(&r).as_str()), (409, "exists"));
    let r = write(&s, json!([{ "op": "create", "collection": "c", "id": "b", "data": {} }]));
    assert_eq!(r.json()["results"][0]["version"], 1);
    let r = write(&s, json!([{ "op": "delete", "collection": "c", "id": "nope" }]));
    assert_eq!((r.status, code(&r).as_str()), (404, "not_found"));
    let r = write(&s, json!([{ "op": "delete", "collection": "c", "id": "b" }]));
    assert_eq!(r.json()["results"][0]["deleted"], true);
    assert_eq!(get(&s, &format!("{PAGE}/doc/c/b")).status, 404);
    let r = write(&s, json!([{ "op": "set", "collection": "c", "id": "z", "data": 5 }]));
    assert_eq!(r.status, 400);

    write(&s, json!([{ "op": "set", "collection": "d", "id": "m", "data": {} }]));
    let all = get(&s, &format!("{PAGE}/docs")).json();
    let ids: Vec<_> = all["docs"]
        .as_array()
        .unwrap()
        .iter()
        .map(|d| (d["collection"].as_str().unwrap(), d["id"].as_str().unwrap()))
        .collect();
    assert_eq!(ids, vec![("c", "a"), ("d", "m")]);
    let one = get(&s, &format!("{PAGE}/docs?collection=c")).json();
    assert_eq!(one["docs"].as_array().unwrap().len(), 1);
    assert!(one["docs"][0].get("collection").is_none());
    let empty = get(&s, &format!("{PAGE}/docs?collection=empty")).json();
    assert_eq!(empty["docs"], json!([]));
    assert!(empty["seq"].as_i64().unwrap() > 0);
}

#[test]
fn if_version() {
    let s = start();
    make_page(&s);
    let r = write(&s, json!([{ "op": "set", "collection": "c", "id": "a", "data": {}, "if_version": 0 }]));
    assert_eq!(r.status, 200);
    let r = write(&s, json!([{ "op": "set", "collection": "c", "id": "a", "data": {}, "if_version": 0 }]));
    assert_eq!((r.status, code(&r).as_str()), (409, "version_conflict"));
    assert_eq!(r.json()["error"]["current"], 1);
    assert_eq!(r.json()["error"]["index"], 0);
    let r = write(&s, json!([{ "op": "update", "collection": "c", "id": "a", "data": {}, "if_version": 1 }]));
    assert_eq!(r.status, 200);
    let r = write(&s, json!([{ "op": "delete", "collection": "c", "id": "a", "if_version": 1 }]));
    assert_eq!(r.json()["error"]["current"], 2);
}

#[test]
fn batch_is_atomic() {
    let s = start();
    make_page(&s);
    let r = write(
        &s,
        json!([
            { "op": "set", "collection": "c", "id": "a", "data": {} },
            { "op": "update", "collection": "c", "id": "missing", "data": {} }
        ]),
    );
    assert_eq!(r.status, 404);
    assert_eq!(r.json()["error"]["index"], 1);
    assert_eq!(get(&s, &format!("{PAGE}/doc/c/a")).status, 404);
    let c = get(&s, &format!("{PAGE}/changes?since=0")).json();
    assert_eq!(c, json!({ "seq": 0, "changes": [] }));
    let r = write(
        &s,
        json!([
            { "op": "set", "collection": "c", "id": "a", "data": {} },
            { "op": "set", "collection": "c", "id": "b", "data": {} }
        ]),
    );
    assert_eq!(r.json()["results"].as_array().unwrap().len(), 2);
    assert_eq!(get(&s, &format!("{PAGE}/changes")).json()["changes"].as_array().unwrap().len(), 2);
}

#[test]
fn changes_feed() {
    let s = start();
    make_page(&s);
    let w1 = write(&s, json!([{ "op": "set", "collection": "c", "id": "a", "data": { "v": 1 } }])).json();
    write(&s, json!([{ "op": "set", "collection": "c", "id": "b", "data": { "v": 2 } }]));
    write(&s, json!([{ "op": "delete", "collection": "c", "id": "a" }]));
    let all = get(&s, &format!("{PAGE}/changes?since=0")).json();
    let list = all["changes"].as_array().unwrap();
    assert_eq!(list.len(), 3);
    assert!(list.windows(2).all(|w| w[0]["seq"].as_i64() < w[1]["seq"].as_i64()));
    assert_eq!(list[0]["deleted"], false);
    assert!(list[0].get("data").is_none());
    assert_eq!(list[1]["data"], json!({ "v": 2 }));
    assert_eq!(list[2]["deleted"], true);
    assert!(list[2].get("data").is_none());
    assert_eq!(all["seq"], list[2]["seq"]);
    let since = w1["seq"].as_i64().unwrap();
    let rest = get(&s, &format!("{PAGE}/changes?since={since}")).json();
    assert_eq!(rest["changes"].as_array().unwrap().len(), 2);
    let none = get(&s, &format!("{PAGE}/changes?since={}", all["seq"])).json();
    assert_eq!(none, json!({ "seq": all["seq"], "changes": [] }));
    assert_eq!(get(&s, &format!("{PAGE}/changes?since=abc")).status, 400);
}

#[test]
fn static_serving() {
    let s = start();
    let files = json!({
        "index.html": "<p>i</p>", "data.json": "{}", "a.js": "1", "s.css": "b", "i.svg": "<svg/>", "p.png": "png", "blob.bin": "x"
    });
    assert_eq!(send(&s, "PUT", &format!("{PAGE}/page"), json!({ "files": files })).status, 201);
    let r = get(&s, "/r/octo/repo/7");
    assert_eq!(r.status, 301);
    assert_eq!(r.header("Location").as_deref(), Some("/r/octo/repo/7/"));
    let r = get(&s, "/r/octo/repo/7/");
    assert_eq!((r.status, r.body.as_str()), (200, "<p>i</p>"));
    assert!(r.header("Content-Type").unwrap().starts_with("text/html"));
    for (path, ctype) in [
        ("data.json", "application/json"),
        ("a.js", "text/javascript"),
        ("s.css", "text/css"),
        ("i.svg", "image/svg+xml"),
        ("p.png", "image/png"),
        ("blob.bin", "application/octet-stream"),
    ] {
        let r = get(&s, &format!("/r/octo/repo/7/{path}"));
        assert_eq!(r.status, 200, "{path}");
        assert!(r.header("Content-Type").unwrap().starts_with(ctype), "{path}");
    }
    assert_eq!(get(&s, "/r/octo/repo/7/missing.js").status, 404);
    assert_eq!(get(&s, "/r/octo/repo/8/").status, 404);
    assert_eq!(get(&s, "/nothing").status, 404);
}

fn put_page(s: &Srv, key: &str) {
    let r = send(s, "PUT", &format!("/api/{key}/page"), json!({ "files": { "index.html": "x" } }));
    assert_eq!(r.status, 201, "{}", r.body);
}

fn put_doc(s: &Srv, key: &str, collection: &str, id: &str, data: Value) {
    let r = send(s, "POST", &format!("/api/{key}/write"), json!({ "ops": [{ "op": "set", "collection": collection, "id": id, "data": data }] }));
    assert_eq!(r.status, 200, "{}", r.body);
}

fn review(s: &Srv, number: u32, title: &str, author: &str, built: &str, snapshot: Option<(&str, &str)>) -> String {
    let key = format!("octo/repo/{number}");
    put_page(s, &key);
    put_doc(s, &key, "review", "meta", json!({ "built_at": built, "pr": { "title": title, "author": author, "head_sha": "aaa", "url": format!("https://github.com/octo/repo/pull/{number}") } }));
    if let Some((state, head)) = snapshot {
        put_doc(s, &key, "github", "snapshot", json!({ "viewer": "me", "pr_state": state, "head_sha": head }));
    }
    key
}

#[test]
fn dashboard_groups_reviews_by_what_they_need_from_me() {
    let s = start();
    let empty = get(&s, "/");
    assert_eq!(empty.status, 200);
    assert!(empty.header("Content-Type").unwrap().starts_with("text/html"));
    assert!(empty.body.contains("No review pages yet."));

    let k = review(&s, 7, "<b>Pushed</b>", "al", "2026-01-03T00:00:00Z", Some(("OPEN", "bbb")));
    put_doc(&s, &k, "github", "snapshot", json!({ "viewer": "me", "pr_state": "OPEN", "head_sha": "bbb", "pending_review": { "id": "r1", "comment_count": 2 } }));
    put_doc(&s, &k, "findings", "f1", json!({ "decision": "open", "commit": "c" }));
    put_doc(&s, &k, "findings", "f2", json!({ "decision": "approved", "commit": "c" }));
    let k = review(&s, 8, "Merged parked", "al", "2026-01-04T00:00:00Z", Some(("MERGED", "bbb")));
    put_doc(&s, &k, "findings", "f1", json!({ "decision": "approved", "parked": true, "commit": "c" }));
    let k = review(&s, 9, "Ready one", "bo", "2026-01-02T00:00:00Z", Some(("OPEN", "aaa")));
    put_doc(&s, &k, "findings", "f1", json!({ "decision": "approved", "commit": "c" }));
    put_doc(&s, &k, "findings", "f2", json!({ "decision": "open", "commit": "c" }));
    put_doc(&s, &k, "findings", "f3", json!({ "decision": "open", "commit": "c" }));
    put_doc(&s, &k, "gh", "f3", json!({ "state": "posted" }));
    put_doc(&s, &k, "findings", "f4", json!({ "decision": "dropped", "commit": "c" }));
    put_doc(&s, &k, "findings", "f5", json!({ "source": "github", "author": "al", "commit": "c" }));
    put_doc(&s, &k, "findings", "f6", json!({ "decision": "dropped", "reason": "not a bug" }));
    review(&s, 10, "My open", "me", "2026-01-05T00:00:00Z", Some(("OPEN", "bbb")));
    let k = review(&s, 11, "My merged parked", "me", "2026-01-01T00:00:00Z", Some(("MERGED", "aaa")));
    put_doc(&s, &k, "findings", "f1", json!({ "decision": "open", "parked": true, "commit": "c" }));
    review(&s, 12, "Closed clean", "al", "2026-01-06T00:00:00Z", Some(("CLOSED", "bbb")));
    review(&s, 13, "My merged clean", "me", "2026-01-06T00:00:00Z", Some(("MERGED", "aaa")));
    let k = review(&s, 14, "No snapshot", "cy", "not a time", None);
    put_doc(&s, &k, "review", "meta", json!({ "built_at": "not a time", "pr": { "title": "No snapshot", "author": "cy", "url": "javascript:alert(1)" } }));
    put_page(&s, "octo/repo/15");

    let body = get(&s, "/").body;
    assert!(body.contains("<h1>Reviews</h1>"));
    assert!(body.contains("&lt;b&gt;Pushed&lt;/b&gt;") && !body.contains("<b>Pushed"));
    assert!(body.contains("href=\"/r/octo/repo/7/\"") && !body.contains("/r/octo/repo/15/"));
    assert!(!body.contains("javascript:"));
    let pos = |needle: &str| body.find(needle).unwrap_or_else(|| panic!("missing {needle}"));
    let order = ["Needs you · 1", "&lt;b&gt;Pushed", "Ready to review · 2", "Ready one", "No snapshot", "Your PRs · 1", "My open", "Archived · 4", "Closed clean", "My merged clean", "Merged parked", "My merged parked"];
    for pair in order.windows(2) {
        assert!(pos(pair[0]) < pos(pair[1]), "{} before {}", pair[0], pair[1]);
    }
    let row = |title: &str| {
        let start = body[..pos(title)].rfind("<li>").unwrap();
        body[start..start + body[start..].find("</li>").unwrap()].to_string()
    };
    let pushed = row("&lt;b&gt;Pushed");
    assert!(pushed.contains("<span>2 findings</span>") && pushed.contains("d</span>") && pushed.contains("New push</span>"), "{pushed}");
    assert!(pushed.contains("<span class=\"sr\"> by al</span>") && pushed.contains("aria-hidden=\"true\">A</span>"));
    assert!(pushed.contains("<span class=\"pend\">2 pending<span class=\"sr\"> review comments</span></span>"), "{pushed}");
    assert!(pushed.contains("</a><a class=\"ghl\" href=\"https://github.com/octo/repo/pull/7\" target=\"_blank\" rel=\"noopener\" aria-label=\"#7 on GitHub\""), "{pushed}");
    assert_eq!(pushed.matches("<a ").count(), 2);
    let parked = row("Merged parked");
    assert!(parked.contains("<span class=\"num\">#8</span><span>merged</span></span>") && parked.contains("1 parked</span>") && !parked.contains("New push"), "{parked}");
    assert!(row("My merged parked").contains("1 parked</span>"));
    let ready = row("Ready one");
    assert!(ready.contains("<span class=\"segs\" aria-hidden=\"true\"><span class=\"review\"></span><span class=\"posted\"></span><span class=\"dropped\"></span><span class=\"open\"></span></span>"), "{ready}");
    assert!(ready.contains("<span class=\"n\">3/4<span class=\"sr\"> decided</span></span>") && !ready.contains("findings"));
    let bare = row("No snapshot");
    assert!(bare.contains("<span class=\"num\">#14</span></span>") && bare.contains("<span class=\"dprog\"></span>"), "{bare}");
    assert!(!bare.contains("class=\"ghl\"") && !bare.contains("class=\"pend\""), "{bare}");
    assert!(row("Ready one").contains("class=\"ghl\"") && !row("Ready one").contains("class=\"pend\""));
    let mine = row("My open");
    assert!(mine.contains("<span>0 findings</span>") && !mine.contains("New push") && !mine.contains("class=\"segs\""), "{mine}");
    assert!(row("Closed clean").contains("<span>closed</span>"));
    assert!(pos("<details class=\"archived\">") < pos("Closed clean") && pos("My merged parked") < pos("</ul></details>"));

    put_doc(&s, "octo/repo/7", "github", "snapshot", json!({ "viewer": "me", "pr_state": "CLOSED", "head_sha": "bbb" }));
    for n in [8, 9, 10, 11, 14] {
        put_doc(&s, &format!("octo/repo/{n}"), "github", "snapshot", json!({ "viewer": "me", "pr_state": "MERGED", "head_sha": "aaa" }));
        put_doc(&s, &format!("octo/repo/{n}"), "findings", "f1", json!({ "decision": "approved" }));
    }
    let body = get(&s, "/").body;
    assert!(body.contains("No open review pages.") && body.contains("Archived · 8"), "{body}");
}

#[test]
fn dashboard_search_matches_titles_authors_and_numbers() {
    let s = start();
    review(&s, 7, "Fix the café menu", "al", "2026-01-03T00:00:00Z", Some(("OPEN", "aaa")));
    review(&s, 8, "Ship a+b totals", "bo", "2026-01-02T00:00:00Z", Some(("OPEN", "aaa")));
    review(&s, 9, "Old merged one", "Cy", "2026-01-01T00:00:00Z", Some(("MERGED", "aaa")));
    put_page(&s, "team/x/1");
    put_doc(&s, "team/x/1", "dashboard", "entry", json!({ "section": "Stacks", "title": "Fix the stack" }));
    let found = |q: &str| {
        let body = get(&s, &format!("/?q={q}")).body;
        [7, 8, 9].into_iter().filter(|n| body.contains(&format!("href=\"/r/octo/repo/{n}/\""))).collect::<Vec<_>>()
    };
    assert_eq!(found("fix"), [7]);
    assert_eq!(found("CAF%C3%A9"), [7]);
    assert_eq!(found("a%2Bb"), [8]);
    assert_eq!(found("a+b"), Vec::<i32>::new());
    assert_eq!(found("cy"), [9]);
    assert_eq!(found("%238"), [8]);
    assert_eq!(found("+"), [7, 8, 9]);
    assert!(get(&s, "/?q=%+1").body.contains("value=\"% 1\"") && get(&s, "/?q=caf%zz").body.contains("value=\"caf%zz\"") && get(&s, "/?q=caf%").body.contains("value=\"caf%\""));
    let body = get(&s, "/?q=fix").body;
    assert!(body.contains("value=\"fix\"") && body.contains("<a class=\"clear\" href=\"/\">Clear</a>"));
    assert!(!body.contains("Fix the stack") && !body.contains("Stacks"));
    assert!(get(&s, "/?q=merged").body.contains("<details class=\"archived\" open>"));
    let none = get(&s, "/?q=%3Cb%3E%22x").body;
    assert!(none.contains("No reviews match “&lt;b&gt;&quot;x”.") && none.contains("value=\"&lt;b&gt;&quot;x\"") && !none.contains("<b>\"x"));
    let plain = get(&s, "/").body;
    assert!(plain.contains("<form role=\"search\" method=\"get\" action=\"/\">") && plain.contains("<label class=\"sr\" for=\"q\">Search titles, authors and numbers</label>"));
    assert!(plain.contains("value=\"\"") && !plain.contains("class=\"clear\"") && plain.contains("Fix the stack") && !plain.contains("archived\" open"));
}

#[test]
fn dashboard_lists_other_pages_below_the_reviews() {
    let s = start();
    review(&s, 8, "Merged one", "al", "2026-02-01T00:00:00Z", Some(("MERGED", "eee")));
    let entry_page = |key: &str, entry: Value| {
        put_page(&s, key);
        put_doc(&s, key, "dashboard", "entry", entry);
    };
    entry_page("team/old/1", json!({ "section": "Stacks", "group": "old", "title": "Old <i>one</i>", "subtitle": "commit 1 · +5 -2", "status": "", "link": "" }));
    entry_page("team/new/1", json!({ "section": "Stacks", "group": "new", "title": "First", "subtitle": "commit 1 · +5 -2", "status": "draft saved", "link": "javascript:alert(1)" }));
    entry_page("team/new/2", json!({ "section": "Stacks", "group": "new", "title": "Second", "subtitle": "commit 2 · +5 -2", "status": "applied", "link": "https://github.com/octo/repo/pull/9" }));
    entry_page("team/loose/1", json!({ "title": "No section or group" }));
    put_page(&s, "team/empty/1");
    let body = get(&s, "/").body;
    assert!(body.contains("<details class=\"entries\"><summary>Stacks · 3</summary>") && body.contains("<details class=\"entries\"><summary>Other pages · 1</summary>"));
    assert!(!body.contains("<h2>Stacks</h2>") && !body.contains("entries\" open"));
    assert!(!body.contains("href=\"/r/team/empty/1/\""));
    assert!(body.contains("Old &lt;i&gt;one&lt;/i&gt;") && !body.contains("<i>one"));
    assert!(body.contains("commit 1 · +5 -2 · draft saved") && body.contains("commit 2 · +5 -2 · applied"));
    assert!(body.contains("href=\"https://github.com/octo/repo/pull/9\"") && !body.contains("javascript:"));
    assert!(body.contains("href=\"/r/team/loose/1/\"") && body.contains("No section or group"));
    let pos = |needle: &str| body.find(needle).unwrap_or_else(|| panic!("missing {needle}"));
    assert!(pos("<h3>new") < pos("<h3>old") && pos("First") < pos("Second"));
    assert!(pos("Merged one") < pos("<summary>Stacks"));
    assert_eq!(get(&s, "/?x=1").status, 200);
    assert_eq!(raw(&s, "GET", "/", &[("Host", "evil.test")], "").status, 403);
}

#[test]
fn dashboard_filters_by_the_repositories_in_the_address() {
    let s = start();
    review(&s, 7, "Fix the menu", "al", "2026-01-03T00:00:00Z", Some(("OPEN", "aaa")));
    for (key, title) in [("acme/shop/3", "Fix the totals"), ("labs/sandbox/4", "Try rounding")] {
        put_page(&s, key);
        put_doc(&s, key, "review", "meta", json!({ "pr": { "title": title, "author": "bo" } }));
    }
    let shown = |path: &str| {
        let body = get(&s, path).body;
        ["octo/repo/7", "acme/shop/3", "labs/sandbox/4"].into_iter().filter(|k| body.contains(&format!("href=\"/r/{k}/\""))).collect::<Vec<_>>()
    };
    assert_eq!(shown("/?repo=acme/shop&repo=labs/*"), ["acme/shop/3", "labs/sandbox/4"]);
    assert_eq!(shown("/?repo=OCTO%2F*&q=fix"), ["octo/repo/7"]);
    assert_eq!(shown("/?repo=bad&repo="), ["octo/repo/7", "acme/shop/3", "labs/sandbox/4"]);
    let body = get(&s, "/?repo=acme/*&q=fix").body;
    assert!(body.contains("Showing 1 of 3") && body.contains("<input type=\"hidden\" name=\"repo\" value=\"acme/*\">"), "{body}");
    assert!(get(&s, "/?repo=gone/x").body.contains("No reviews in the selected repositories."));
}

#[test]
fn bad_keys() {
    let s = start();
    for path in [
        "/api/octo/repo/x/page",
        "/api/octo/repo/1234567890/page",
        "/api/../repo/1/page",
        "/api/./repo/1/page",
        "/api/oc%20to/repo/1/page",
        "/r/octo/repo/abc/",
    ] {
        let r = get(&s, path);
        assert_eq!((r.status, code(&r).as_str()), (400, "bad_key"), "{path}");
    }
    make_page(&s);
    assert_eq!(get(&s, &format!("{PAGE}/docs?collection=a%20b")).status, 400);
    assert_eq!(get(&s, &format!("{PAGE}/doc/c/a.b")).status, 400);
    let r = write(&s, json!([{ "op": "set", "collection": "c d", "id": "a", "data": {} }]));
    assert_eq!((r.status, code(&r).as_str()), (400, "bad_key"));
}

#[test]
fn oversize_body_rejected() {
    let s = start();
    make_page(&s);
    let big = "x".repeat(20 * 1024 * 1024 + 10);
    let mut c = TcpStream::connect(("127.0.0.1", s.port)).unwrap();
    let head = format!(
        "POST {PAGE}/write HTTP/1.1\r\nHost: {HOST}\r\nContent-Type: application/json\r\nX-Review-Site: 1\r\nConnection: close\r\nContent-Length: {}\r\n\r\n",
        big.len()
    );
    c.write_all(head.as_bytes()).unwrap();
    let _ = c.write_all(big.as_bytes());
    let mut buf = Vec::new();
    let _ = c.read_to_end(&mut buf);
    assert!(String::from_utf8_lossy(&buf).starts_with("HTTP/1.1 413"));
}

#[test]
fn settings_default_then_write_and_read_back() {
    let s = start();
    let r = get(&s, "/api/settings");
    assert_eq!(r.status, 200, "{}", r.body);
    let v = r.json();
    assert_eq!(v["version"], 0);
    assert_eq!(v["settings"], json!({ "repro_on_request": true, "repro_attempts": 2, "repro_eager": false, "watch_on": true, "dispatch_on": false, "dispatch_rounds": false, "dispatch_reviews_per_day": 5, "dispatch_rounds_per_day": 4 }));
    assert_eq!(v["defaults"], v["settings"]);
    let w = send(&s, "PUT", "/api/settings", json!({ "settings": { "repro_on_request": false, "repro_attempts": 4, "repro_eager": true, "watch_on": true, "dispatch_on": false, "dispatch_rounds": false, "dispatch_reviews_per_day": 5, "dispatch_rounds_per_day": 4 }, "if_version": 0 }));
    assert_eq!(w.status, 200, "{}", w.body);
    assert_eq!(w.json()["version"], 1);
    let again = get(&s, "/api/settings").json();
    assert_eq!(again["version"], 1);
    assert_eq!(again["settings"], json!({ "repro_on_request": false, "repro_attempts": 4, "repro_eager": true, "watch_on": true, "dispatch_on": false, "dispatch_rounds": false, "dispatch_reviews_per_day": 5, "dispatch_rounds_per_day": 4 }));
    assert_eq!(again["defaults"]["repro_attempts"], 2);
}

#[test]
fn settings_stale_version_is_refused() {
    let s = start();
    let body = json!({ "settings": { "repro_on_request": true, "repro_attempts": 3, "repro_eager": false, "watch_on": true, "dispatch_on": false, "dispatch_rounds": false, "dispatch_reviews_per_day": 5, "dispatch_rounds_per_day": 4 } });
    assert_eq!(send(&s, "PUT", "/api/settings", body.clone()).status, 200);
    let mut stale = body.clone();
    stale["if_version"] = json!(0);
    let r = send(&s, "PUT", "/api/settings", stale);
    assert_eq!(r.status, 409);
    assert_eq!(code(&r), "version_conflict");
    assert_eq!(r.json()["error"]["current"], 1);
    assert_eq!(get(&s, "/api/settings").json()["version"], 1);
}

#[test]
fn settings_unknown_keys_and_bad_values_are_refused_not_stored() {
    let s = start();
    let ok = json!({ "repro_on_request": true, "repro_attempts": 2, "repro_eager": false, "watch_on": true, "dispatch_on": false, "dispatch_rounds": false, "dispatch_reviews_per_day": 5, "dispatch_rounds_per_day": 4 });
    let cases = vec![
        json!({ "repro_on_request": true, "repro_attempts": 2, "repro_eager": false, "extra": 1, "watch_on": true, "dispatch_on": false, "dispatch_rounds": false, "dispatch_reviews_per_day": 5, "dispatch_rounds_per_day": 4 }),
        json!({ "repro_on_request": true, "repro_attempts": 0, "repro_eager": false, "watch_on": true, "dispatch_on": false, "dispatch_rounds": false, "dispatch_reviews_per_day": 5, "dispatch_rounds_per_day": 4 }),
        json!({ "repro_on_request": true, "repro_attempts": 6, "repro_eager": false, "watch_on": true, "dispatch_on": false, "dispatch_rounds": false, "dispatch_reviews_per_day": 5, "dispatch_rounds_per_day": 4 }),
        json!({ "repro_on_request": true, "repro_attempts": 2.5, "repro_eager": false, "watch_on": true, "dispatch_on": false, "dispatch_rounds": false, "dispatch_reviews_per_day": 5, "dispatch_rounds_per_day": 4 }),
        json!({ "repro_on_request": true, "repro_attempts": "2", "repro_eager": false, "watch_on": true, "dispatch_on": false, "dispatch_rounds": false, "dispatch_reviews_per_day": 5, "dispatch_rounds_per_day": 4 }),
        json!({ "repro_on_request": "yes", "repro_attempts": 2, "repro_eager": false, "watch_on": true, "dispatch_on": false, "dispatch_rounds": false, "dispatch_reviews_per_day": 5, "dispatch_rounds_per_day": 4 }),
        json!({ "repro_on_request": true, "repro_attempts": 2, "repro_eager": false, "watch_on": true, "dispatch_on": false }),
    ];
    for c in cases {
        let r = send(&s, "PUT", "/api/settings", json!({ "settings": c }));
        assert_eq!(r.status, 400, "{c} -> {}", r.body);
        assert_eq!(code(&r), "bad_settings");
    }
    let r = send(&s, "PUT", "/api/settings", json!({ "nope": ok }));
    assert_eq!(r.status, 400);
    let v = get(&s, "/api/settings").json();
    assert_eq!(v["version"], 0);
}

#[test]
fn settings_writes_have_the_same_request_protection() {
    let s = start();
    let body = json!({ "settings": { "repro_on_request": false, "repro_attempts": 2, "repro_eager": false, "watch_on": true, "dispatch_on": false, "dispatch_rounds": false, "dispatch_reviews_per_day": 5, "dispatch_rounds_per_day": 4 } }).to_string();
    let cases: Vec<Vec<(&str, &str)>> = vec![
        vec![("Host", HOST), ("Content-Type", "application/json")],
        vec![("Host", HOST), ("Content-Type", "text/plain"), ("X-Review-Site", "1")],
        vec![("Host", HOST), ("Content-Type", "application/json"), ("X-Review-Site", "1"), ("Origin", "http://evil.example")],
    ];
    for h in cases {
        let r = raw(&s, "PUT", "/api/settings", &h, &body);
        assert_eq!(r.status, 403);
        assert_eq!(code(&r), "bad_request_origin");
    }
    let r = raw(&s, "GET", "/api/settings", &[("Host", "evil.example")], "");
    assert_eq!(r.status, 403);
    assert_eq!(get(&s, "/api/settings").json()["version"], 0);
}

#[test]
fn settings_page_is_served_and_linked_from_the_dashboard() {
    let s = start();
    let r = get(&s, "/settings");
    assert_eq!(r.status, 200);
    assert!(r.header("Content-Type").unwrap().starts_with("text/html"));
    for needle in ["repro_on_request", "repro_attempts", "repro_eager", "X-Review-Site", "/api/settings"] {
        assert!(r.body.contains(needle), "missing {needle}");
    }
    assert!(get(&s, "/").body.contains("href=\"/settings\""));
}

#[cfg(target_os = "linux")]
mod socket_activation {
    use super::*;
    use std::os::unix::io::AsRawFd;
    use std::os::unix::process::CommandExt;

    extern "C" {
        fn dup2(old: i32, new: i32) -> i32;
        fn fcntl(fd: i32, cmd: i32, ...) -> i32;
    }

    fn activated(listener: &TcpListener, bind_port: u16, dir: &std::path::Path) -> Child {
        let fd = listener.as_raw_fd();
        let mut cmd = Command::new("sh");
        cmd.args(["-c", "LISTEN_PID=$$ LISTEN_FDS=1 exec \"$0\" \"$@\"", env!("CARGO_BIN_EXE_review-site")])
            .args(["--bind", &format!("127.0.0.1:{bind_port}"), "--db"])
            .arg(dir.join("t.sqlite3"))
            .args(["--allow-host", HOST, "--idle-exit", "1"])
            .stderr(Stdio::null());
        unsafe {
            cmd.pre_exec(move || {
                // Duplicate first: if the listener is already fd 3, dup2 would keep its close-on-exec flag.
                let high = fcntl(fd, 0, 10);
                if high < 0 || dup2(high, 3) < 0 {
                    return Err(std::io::Error::last_os_error());
                }
                Ok(())
            });
        }
        cmd.spawn_serialized().unwrap()
    }

    fn health(port: u16) -> String {
        let mut c = TcpStream::connect(("127.0.0.1", port)).unwrap();
        c.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
        c.write_all(format!("GET /healthz HTTP/1.1\r\nHost: {HOST}\r\nConnection: close\r\n\r\n").as_bytes()).unwrap();
        let mut buf = Vec::new();
        c.read_to_end(&mut buf).unwrap();
        String::from_utf8_lossy(&buf).to_string()
    }

    #[test]
    fn an_inherited_socket_is_served_and_the_idle_exit_leaves_it_usable() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let dir = std::env::temp_dir().join(format!("review-site-act-{}-{port}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        seed_watch_off(&dir);
        let mut first = activated(&listener, port, &dir);
        assert!(health(port).contains("200"));
        assert_eq!(wait_exit(&mut first, 6).and_then(|s| s.code()), Some(0));
        let mut second = activated(&listener, port, &dir);
        assert!(health(port).contains("200"), "the same port answers again after an idle exit");
        let _ = second.kill();
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn an_inherited_socket_on_another_port_is_refused() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let other = TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
        let dir = std::env::temp_dir().join(format!("review-site-act2-{}-{port}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let mut child = activated(&listener, other, &dir);
        let code = wait_exit(&mut child, 6).and_then(|s| s.code());
        let _ = child.kill();
        let _ = std::fs::remove_dir_all(&dir);
        assert_eq!(code, Some(2));
    }
}

mod watching {
    use super::*;
    use std::os::unix::fs::PermissionsExt;
    use std::path::{Path, PathBuf};

    fn script(path: &Path, body: &str) {
        std::fs::write(path, body).unwrap();
        std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o755)).unwrap();
    }

    fn start_watch(extra: &[&str]) -> Srv {
        start_watch_with(extra, |_| {})
    }

    fn start_watch_with(extra: &[&str], before: impl FnOnce(&Path)) -> Srv {
        let port = free_port();
        let dir = std::env::temp_dir().join(format!("review-site-watch-{}-{port}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let d = dir.display().to_string();
        script(
            &dir.join("gh"),
            &format!("#!/bin/sh\necho \"$*\" >> '{d}/gh-calls'\ncase \"$*\" in\n*search/issues*) cat '{d}/search.json' ;;\n*pulls/*) n=${{2##*/}}; cat \"{d}/pull-$n.json\" ;;\n*) exit 1 ;;\nesac\n"),
        );
        script(
            &dir.join("cmd.sh"),
            &format!("#!/bin/sh\necho \"$1 start $2 unattended=$REVIEW_PAGE_UNATTENDED\" >> '{d}/cmd-log'\n[ \"$1\" = sync ] || sleep 0.4\necho \"$1 end $2\" >> '{d}/cmd-log'\n"),
        );
        script(&dir.join("status.sh"), &format!("#!/bin/sh\necho \"$1\" >> '{d}/rs-log'\nexit $(cat '{d}/rs-exit')\n"));
        std::fs::write(dir.join("rs-exit"), "1").unwrap();
        std::fs::write(dir.join("search.json"), r#"{"items":[]}"#).unwrap();
        before(&dir);
        let cmd = |name: &str| json!([format!("{d}/cmd.sh"), name, "{key}"]).to_string();
        let child = Command::new(env!("CARGO_BIN_EXE_review-site"))
            .args(["--bind", &format!("127.0.0.1:{port}"), "--db"])
            .arg(dir.join("t.sqlite3"))
            .args(["--allow-host", HOST, "--watch-interval-ms", "200", "--state-dir"])
            .arg(dir.join("state"))
            .args(["--gh"])
            .arg(dir.join("gh"))
            .args(["--sync-command", &cmd("sync"), "--review-command", &cmd("review"), "--round-command", &cmd("round")])
            .args(["--round-status-command", &json!([format!("{d}/status.sh"), "{key}"]).to_string()])
            .args(["--round-settle", "0", "--review-settle", "0"])
            .args(extra)
            .stderr(Stdio::null())
            .spawn_serialized()
            .unwrap();
        let srv = Srv { child, port, dir };
        for _ in 0..100 {
            if TcpStream::connect(("127.0.0.1", port)).is_ok() {
                return srv;
            }
            std::thread::sleep(Duration::from_millis(50));
        }
        panic!("server did not start");
    }

    fn until(secs: u64, mut f: impl FnMut() -> bool) -> bool {
        for _ in 0..secs * 20 {
            if f() {
                return true;
            }
            std::thread::sleep(Duration::from_millis(50));
        }
        false
    }

    fn lines(s: &Srv, name: &str) -> Vec<String> {
        std::fs::read_to_string(s.dir.join(name)).unwrap_or_default().lines().map(String::from).collect()
    }

    fn count(s: &Srv, name: &str, needle: &str) -> usize {
        lines(s, name).iter().filter(|l| l.contains(needle)).count()
    }

    fn pull(s: &Srv, n: u32, updated: &str, sha: &str, state: &str) {
        std::fs::write(s.dir.join(format!("pull-{n}.json")), json!({ "updated_at": updated, "head": { "sha": sha }, "state": state }).to_string()).unwrap();
    }

    fn page(s: &Srv, n: u32) {
        let r = send(s, "PUT", &format!("/api/acme/shop/{n}/page"), json!({ "files": { "index.html": "<h1>hi</h1>" } }));
        assert_eq!(r.status, 201, "{}", r.body);
    }

    fn settings(s: &Srv, over: Value) {
        let cur = get(s, "/api/settings").json();
        let mut st = cur["settings"].clone();
        for (k, v) in over.as_object().unwrap() {
            st[k] = v.clone();
        }
        let r = send(s, "PUT", "/api/settings", json!({ "settings": st, "if_version": cur["version"] }));
        assert_eq!(r.status, 200, "{}", r.body);
    }

    fn two_ticks(s: &Srv, needle: &str) {
        let before = count(s, "gh-calls", needle);
        assert!(until(5, || count(s, "gh-calls", needle) >= before + 2), "no two checks of {needle}");
    }

    #[test]
    fn a_settings_row_from_before_the_new_keys_loads_with_defaults_under_it() {
        let s = start();
        let c = rusqlite::Connection::open(s.dir.join("t.sqlite3")).unwrap();
        c.execute(
            "INSERT INTO settings VALUES(1, ?1, 5)",
            [json!({ "repro_on_request": false, "repro_attempts": 3, "repro_eager": true }).to_string()],
        )
        .unwrap();
        let v = get(&s, "/api/settings").json();
        assert_eq!(v["version"], 5);
        assert_eq!(
            v["settings"],
            json!({ "repro_on_request": false, "repro_attempts": 3, "repro_eager": true, "watch_on": true, "dispatch_on": false, "dispatch_rounds": false, "dispatch_reviews_per_day": 5, "dispatch_rounds_per_day": 4 })
        );
        settings(&s, json!({ "dispatch_on": true }));
        assert_eq!(get(&s, "/api/settings").json()["settings"]["dispatch_on"], true);
    }

    #[test]
    fn the_new_settings_must_be_booleans() {
        let s = start();
        let ok = get(&s, "/api/settings").json()["settings"].clone();
        for key in ["watch_on", "dispatch_on", "dispatch_rounds"] {
            for bad in [json!("yes"), json!(1), Value::Null] {
                let mut st = ok.clone();
                st[key] = bad.clone();
                let r = send(&s, "PUT", "/api/settings", json!({ "settings": st }));
                assert_eq!(r.status, 400, "{key} {bad}");
                assert_eq!(code(&r), "bad_settings");
            }
        }
        assert_eq!(get(&s, "/api/settings").json()["version"], 0);
    }

    #[test]
    fn the_daily_caps_accept_zero_to_fifty_and_refuse_the_rest() {
        let s = start();
        let ok = get(&s, "/api/settings").json()["settings"].clone();
        assert_eq!(ok["dispatch_reviews_per_day"], 5);
        assert_eq!(ok["dispatch_rounds_per_day"], 4);
        for key in ["dispatch_reviews_per_day", "dispatch_rounds_per_day"] {
            for bad in [json!(51), json!(-1), json!(1.5), json!("3"), Value::Null] {
                let mut st = ok.clone();
                st[key] = bad.clone();
                let r = send(&s, "PUT", "/api/settings", json!({ "settings": st }));
                assert_eq!(r.status, 400, "{key} {bad}");
                assert!(r.body.contains("an integer from 0 to 50"), "{}", r.body);
            }
            settings(&s, json!({ key: 0 }));
            settings(&s, json!({ key: 50 }));
        }
    }

    #[test]
    fn a_review_cap_starts_some_and_leaves_the_rest_undispatched() {
        let s = start_watch(&["--watch-repo", "acme/shop"]);
        std::fs::write(s.dir.join("search.json"), r#"{"items":[{"number":9},{"number":8}]}"#).unwrap();
        settings(&s, json!({ "dispatch_on": true, "dispatch_reviews_per_day": 1 }));
        assert!(until(5, || count(&s, "cmd-log", "review end") == 1));
        two_ticks(&s, "search/issues");
        two_ticks(&s, "search/issues");
        assert_eq!(count(&s, "cmd-log", "review start"), 1);
        let c = rusqlite::Connection::open(s.dir.join("t.sqlite3")).unwrap();
        let rows: i64 = c.query_row("SELECT COUNT(*) FROM dispatched_reviews", [], |r| r.get(0)).unwrap();
        assert_eq!(rows, 1, "the pull request over the cap is not recorded");
        assert!(until(5, || get(&s, "/settings").body.contains("1 of 1 reviews")));
        assert!(get(&s, "/settings").body.contains("cap reached; the rest wait until 00:00 UTC"));
    }

    #[test]
    fn a_review_cap_of_zero_starts_them_all() {
        let s = start_watch(&["--watch-repo", "acme/shop"]);
        std::fs::write(s.dir.join("search.json"), r#"{"items":[{"number":9},{"number":8},{"number":6}]}"#).unwrap();
        settings(&s, json!({ "dispatch_on": true, "dispatch_reviews_per_day": 0 }));
        assert!(until(8, || count(&s, "cmd-log", "review end") == 3));
        assert!(until(5, || get(&s, "/settings").body.contains("3 reviews (no cap)")));
    }

    #[test]
    fn a_review_waits_until_the_request_has_stood_for_the_settle_window() {
        let s = start_watch(&["--watch-repo", "acme/shop", "--review-settle-ms", "1500"]);
        std::fs::write(s.dir.join("search.json"), r#"{"items":[{"number":9}]}"#).unwrap();
        settings(&s, json!({ "dispatch_on": true }));
        two_ticks(&s, "search/issues");
        assert_eq!(count(&s, "cmd-log", "review start"), 0, "still inside the window");
        assert!(until(5, || count(&s, "cmd-log", "review start acme/shop/9") == 1));
    }

    #[test]
    fn a_request_withdrawn_inside_the_window_starts_no_review_and_restarts_the_clock() {
        let s = start_watch(&["--watch-repo", "acme/shop", "--review-settle-ms", "1500"]);
        std::fs::write(s.dir.join("search.json"), r#"{"items":[{"number":9}]}"#).unwrap();
        settings(&s, json!({ "dispatch_on": true }));
        std::thread::sleep(Duration::from_millis(900));
        std::fs::write(s.dir.join("search.json"), r#"{"items":[]}"#).unwrap();
        two_ticks(&s, "search/issues");
        std::fs::write(s.dir.join("search.json"), r#"{"items":[{"number":9}]}"#).unwrap();
        std::thread::sleep(Duration::from_millis(800));
        assert_eq!(count(&s, "cmd-log", "review start"), 0, "the first request's time does not count");
        assert!(until(5, || count(&s, "cmd-log", "review start acme/shop/9") == 1));
    }

    #[test]
    fn a_round_cap_holds_the_second_round_until_the_cap_allows_it() {
        let s = start_watch(&[]);
        settings(&s, json!({ "dispatch_on": true, "dispatch_rounds": true, "dispatch_rounds_per_day": 1 }));
        std::fs::write(s.dir.join("rs-exit"), "0").unwrap();
        for n in [7, 8] {
            pull(&s, n, "t1", "aaa", "open");
            page(&s, n);
        }
        two_ticks(&s, "pulls/8");
        for n in [7, 8] {
            pull(&s, n, "t2", "aaa", "open");
        }
        assert!(until(5, || count(&s, "cmd-log", "round end") == 1));
        two_ticks(&s, "pulls/8");
        two_ticks(&s, "pulls/8");
        assert_eq!(count(&s, "cmd-log", "round start"), 1);
        assert_eq!(count(&s, "rs-log", ""), 1, "no round-status call while the cap is reached");
        settings(&s, json!({ "dispatch_rounds_per_day": 0 }));
        assert!(until(8, || count(&s, "cmd-log", "round end") == 2), "the held round fires once the cap allows it");
    }

    #[test]
    fn the_settings_page_has_the_new_checkboxes() {
        let s = start();
        let body = get(&s, "/settings").body;
        for needle in ["watch_on", "dispatch_on", "dispatch_rounds", "Backup:", "Watch:", "Recent dispatches"] {
            assert!(body.contains(needle), "missing {needle}");
        }
    }

    #[test]
    fn a_page_is_refreshed_only_when_its_pull_request_changed() {
        let s = start_watch(&[]);
        pull(&s, 7, "t1", "aaa", "open");
        page(&s, 7);
        two_ticks(&s, "pulls/7");
        assert_eq!(count(&s, "cmd-log", "sync"), 0, "first sight is not a change");
        assert!(lines(&s, "gh-calls")[0].starts_with("api repos/acme/shop/pulls/7"));
        pull(&s, 7, "t2", "aaa", "open");
        assert!(until(5, || count(&s, "cmd-log", "sync start acme/shop/7") == 1));
        two_ticks(&s, "pulls/7");
        assert_eq!(count(&s, "cmd-log", "sync start"), 1, "an unchanged pull request is not refreshed again");
        pull(&s, 7, "t2", "bbb", "open");
        assert!(until(5, || count(&s, "cmd-log", "sync start acme/shop/7") == 2), "a new head refreshes too");
    }

    #[test]
    fn the_reviewers_asked_for_are_recorded_and_unknown_when_a_team_is_asked() {
        let s = start_watch(&[]);
        for (n, body) in [
            (7, json!({ "requested_reviewers": [{ "login": "me" }, { "login": "bob" }], "requested_teams": [] })),
            (8, json!({ "requested_reviewers": [], "requested_teams": [{ "slug": "core" }] })),
            (9, json!({})),
        ] {
            let mut pull = json!({ "updated_at": "t1", "head": { "sha": "aaa" }, "state": "open" });
            pull.as_object_mut().unwrap().extend(body.as_object().unwrap().clone());
            std::fs::write(s.dir.join(format!("pull-{n}.json")), pull.to_string()).unwrap();
            page(&s, n);
        }
        let c = rusqlite::Connection::open(s.dir.join("t.sqlite3")).unwrap();
        let asked = |n: u32| c.query_row("SELECT requested FROM watch_seen WHERE key=?1", [format!("acme/shop/{n}")], |r| r.get::<_, Option<String>>(0));
        assert!(until(5, || asked(9).is_ok()));
        assert_eq!(asked(7).unwrap().as_deref(), Some(r#"["me","bob"]"#));
        assert_eq!(asked(8).unwrap(), None);
        assert_eq!(asked(9).unwrap(), None);
    }

    #[test]
    fn a_closed_pull_request_is_polled_once_and_an_open_one_every_tick() {
        let s = start_watch(&[]);
        pull(&s, 7, "t1", "aaa", "open");
        pull(&s, 8, "t1", "aaa", "closed");
        page(&s, 7);
        page(&s, 8);
        two_ticks(&s, "pulls/7");
        two_ticks(&s, "pulls/7");
        assert_eq!(count(&s, "gh-calls", "pulls/8"), 1);
    }

    #[test]
    fn a_watch_seen_table_from_before_the_state_columns_is_upgraded() {
        let s = start_watch_with(&[], |dir| {
            let c = rusqlite::Connection::open(dir.join("t.sqlite3")).unwrap();
            c.execute_batch(
                "CREATE TABLE watch_seen(key TEXT PRIMARY KEY, updated_at TEXT NOT NULL, head_sha TEXT NOT NULL);
                 INSERT INTO watch_seen VALUES('acme/shop/8', 't1', 'aaa');",
            )
            .unwrap();
        });
        pull(&s, 8, "t1", "aaa", "closed");
        page(&s, 8);
        assert!(until(5, || count(&s, "gh-calls", "pulls/8") == 1));
        let c = rusqlite::Connection::open(s.dir.join("t.sqlite3")).unwrap();
        assert!(until(5, || c.query_row("SELECT state FROM watch_seen WHERE key='acme/shop/8'", [], |r| r.get::<_, Option<String>>(0)).unwrap().as_deref() == Some("closed")));
        std::thread::sleep(Duration::from_millis(600));
        assert_eq!(count(&s, "gh-calls", "pulls/8"), 1);
    }

    #[test]
    fn a_gh_call_that_outlasts_the_timeout_is_killed_and_reported() {
        let s = start_watch_with(&["--gh-timeout-ms", "300"], |dir| {
            script(&dir.join("gh"), &format!("#!/bin/sh\necho \"$*\" >> '{}/gh-calls'\nexec sleep 30\n", dir.display()));
        });
        page(&s, 7);
        assert!(until(10, || get(&s, "/settings").body.contains("timed out after 300ms")), "{}", get(&s, "/settings").body);
        assert!(until(5, || count(&s, "gh-calls", "pulls/7") >= 2), "the loop keeps going after a timeout");
    }

    #[test]
    fn old_dispatch_logs_are_pruned_and_fresh_logs_and_other_files_are_left() {
        let s = start_watch_with(&[], |dir| {
            let d = dir.join("state/dispatch");
            std::fs::create_dir_all(&d).unwrap();
            let long_ago = std::time::SystemTime::now() - Duration::from_secs(31 * 24 * 3600);
            for n in ["old-sync-acme-shop-7.log", "old-notes.txt"] {
                let f = std::fs::File::create(d.join(n)).unwrap();
                f.set_modified(long_ago).unwrap();
            }
            std::fs::write(d.join("fresh-sync-acme-shop-7.log"), "x").unwrap();
        });
        let d = s.dir.join("state/dispatch");
        assert!(until(5, || !d.join("old-sync-acme-shop-7.log").exists()));
        assert!(d.join("fresh-sync-acme-shop-7.log").exists());
        assert!(d.join("old-notes.txt").exists());
    }

    #[test]
    fn a_watch_off_setting_stops_the_checks() {
        let s = start_watch(&[]);
        settings(&s, json!({ "watch_on": false }));
        std::thread::sleep(Duration::from_millis(500));
        page(&s, 7);
        pull(&s, 7, "t1", "aaa", "open");
        std::thread::sleep(Duration::from_millis(800));
        assert_eq!(count(&s, "gh-calls", "pulls"), 0);
    }

    #[test]
    fn a_new_review_request_starts_one_review_and_only_with_dispatch_on() {
        let s = start_watch(&["--watch-repo", "acme/shop"]);
        std::fs::write(s.dir.join("search.json"), r#"{"items":[{"number":9},{"number":7}]}"#).unwrap();
        pull(&s, 7, "t1", "aaa", "open");
        page(&s, 7);
        two_ticks(&s, "search/issues");
        assert!(lines(&s, "gh-calls").iter().any(|l| l.contains("review-requested:@me repo:acme/shop")));
        assert_eq!(count(&s, "cmd-log", "review"), 0, "dispatch is off by default");
        settings(&s, json!({ "dispatch_on": true }));
        let marker = s.dir.join("state/reviews/acme/shop/9/live-run.json");
        assert!(until(5, || marker.exists()), "marker while the review runs");
        let run: Value = serde_json::from_str(&std::fs::read_to_string(&marker).unwrap()).unwrap();
        assert_eq!(run["kind"], "review");
        assert!(run["pid"].as_u64().unwrap() > 0);
        assert!(run["started_at"].as_str().unwrap().ends_with('Z'));
        assert!(until(5, || count(&s, "cmd-log", "review end acme/shop/9") == 1));
        assert!(until(2, || !marker.exists()), "marker gone after the review");
        two_ticks(&s, "search/issues");
        two_ticks(&s, "search/issues");
        assert_eq!(count(&s, "cmd-log", "review start"), 1, "once per pull request, and not for the one with a page");
        assert!(lines(&s, "cmd-log")[0].ends_with("unattended=1"));
        let body = get(&s, "/settings").body;
        assert!(body.contains("acme/shop/9"));
        assert!(body.contains("<td>review</td>"));
    }

    #[test]
    fn a_round_starts_only_when_the_round_status_says_one_is_due() {
        let s = start_watch(&[]);
        settings(&s, json!({ "dispatch_on": true }));
        pull(&s, 7, "t1", "aaa", "open");
        page(&s, 7);
        two_ticks(&s, "pulls/7");
        pull(&s, 7, "t2", "aaa", "open");
        assert!(until(5, || count(&s, "cmd-log", "sync start") == 1));
        two_ticks(&s, "pulls/7");
        assert_eq!(count(&s, "rs-log", ""), 0, "rounds are off by default");
        settings(&s, json!({ "dispatch_rounds": true }));
        std::fs::write(s.dir.join("rs-exit"), "0").unwrap();
        pull(&s, 7, "t3", "aaa", "open");
        assert!(until(5, || count(&s, "cmd-log", "round start acme/shop/7") == 1));
        assert_eq!(lines(&s, "rs-log"), ["acme/shop/7"]);
        assert!(until(3, || count(&s, "cmd-log", "round end") == 1));
        pull(&s, 8, "t1", "aaa", "open");
        page(&s, 8);
        two_ticks(&s, "pulls/8");
        pull(&s, 8, "t2", "aaa", "closed");
        assert!(until(5, || count(&s, "cmd-log", "sync start") == 3));
        std::thread::sleep(Duration::from_millis(600));
        assert_eq!(count(&s, "rs-log", ""), 1, "a closed pull request is not checked for a round");
        std::fs::write(s.dir.join("rs-exit"), "1").unwrap();
        pull(&s, 7, "t5", "aaa", "open");
        assert!(until(5, || count(&s, "rs-log", "") == 2));
        two_ticks(&s, "pulls/7");
        assert_eq!(count(&s, "cmd-log", "round start"), 1, "exit 1 means nothing is due");
        std::fs::write(s.dir.join("rs-exit"), "2").unwrap();
        pull(&s, 7, "t6", "aaa", "open");
        assert!(until(5, || count(&s, "rs-log", "") == 3));
        two_ticks(&s, "pulls/7");
        assert_eq!(count(&s, "cmd-log", "round start"), 1, "any other exit is not a due round");
    }

    #[test]
    fn two_changes_inside_the_settle_window_make_one_round_status_call_after_it() {
        let s = start_watch(&["--round-settle-ms", "1500"]);
        settings(&s, json!({ "dispatch_on": true, "dispatch_rounds": true }));
        std::fs::write(s.dir.join("rs-exit"), "0").unwrap();
        pull(&s, 7, "t1", "aaa", "open");
        page(&s, 7);
        two_ticks(&s, "pulls/7");
        pull(&s, 7, "t2", "aaa", "open");
        assert!(until(5, || count(&s, "cmd-log", "sync start") == 1));
        std::thread::sleep(Duration::from_millis(600));
        pull(&s, 7, "t3", "bbb", "open");
        assert!(until(5, || count(&s, "cmd-log", "sync start") == 2));
        std::thread::sleep(Duration::from_millis(900));
        assert_eq!(count(&s, "rs-log", ""), 0, "still inside the window of the last change");
        assert!(until(5, || count(&s, "cmd-log", "round start acme/shop/7") == 1));
        two_ticks(&s, "pulls/7");
        assert_eq!(lines(&s, "rs-log"), ["acme/shop/7"]);
        assert_eq!(count(&s, "cmd-log", "round start"), 1);
    }

    #[test]
    fn a_change_seen_while_rounds_are_off_never_fires_a_round_later() {
        let s = start_watch(&["--round-settle-ms", "600"]);
        settings(&s, json!({ "dispatch_on": true }));
        std::fs::write(s.dir.join("rs-exit"), "0").unwrap();
        pull(&s, 7, "t1", "aaa", "open");
        page(&s, 7);
        two_ticks(&s, "pulls/7");
        pull(&s, 7, "t2", "aaa", "open");
        assert!(until(5, || count(&s, "cmd-log", "sync start") == 1));
        two_ticks(&s, "pulls/7");
        settings(&s, json!({ "dispatch_rounds": true }));
        std::thread::sleep(Duration::from_millis(1200));
        assert_eq!(count(&s, "rs-log", ""), 0);
        assert_eq!(count(&s, "cmd-log", "round start"), 0);
    }

    #[test]
    fn a_watch_seen_table_from_before_the_round_columns_is_upgraded() {
        let s = start_watch_with(&[], |dir| {
            let c = rusqlite::Connection::open(dir.join("t.sqlite3")).unwrap();
            c.execute_batch(
                "CREATE TABLE watch_seen(key TEXT PRIMARY KEY, updated_at TEXT NOT NULL, head_sha TEXT NOT NULL, state TEXT, last_checked_at TEXT);
                 INSERT INTO watch_seen VALUES('acme/shop/7', 't1', 'aaa', 'open', NULL);",
            )
            .unwrap();
        });
        settings(&s, json!({ "dispatch_on": true, "dispatch_rounds": true }));
        std::fs::write(s.dir.join("rs-exit"), "0").unwrap();
        pull(&s, 7, "t2", "aaa", "open");
        page(&s, 7);
        assert!(until(5, || count(&s, "cmd-log", "round start acme/shop/7") == 1));
    }

    #[test]
    fn two_queued_dispatches_never_overlap() {
        let s = start_watch(&[]);
        settings(&s, json!({ "dispatch_on": true, "dispatch_rounds": true }));
        std::fs::write(s.dir.join("rs-exit"), "0").unwrap();
        for n in [7, 8] {
            pull(&s, n, "t1", "aaa", "open");
            page(&s, n);
        }
        two_ticks(&s, "pulls/8");
        for n in [7, 8] {
            pull(&s, n, "t2", "aaa", "open");
        }
        assert!(until(8, || count(&s, "cmd-log", "round") == 4));
        let order: Vec<String> = lines(&s, "cmd-log").into_iter().filter(|l| l.starts_with("round")).map(|l| l.split(' ').take(3).collect::<Vec<_>>().join(" ")).collect();
        let first = if order[0].ends_with("/7") { 7 } else { 8 };
        let second = 15 - first;
        assert_eq!(
            order,
            [format!("round start acme/shop/{first}"), format!("round end acme/shop/{first}"), format!("round start acme/shop/{second}"), format!("round end acme/shop/{second}")]
        );
    }

    #[test]
    fn no_route_starts_a_sync_or_a_dispatch() {
        let s = start_watch(&[]);
        settings(&s, json!({ "watch_on": false, "dispatch_on": true, "dispatch_rounds": true }));
        page(&s, 7);
        for path in ["/dispatch", "/sync", "/watch", "/api/dispatch", "/api/sync", "/api/watch", "/api/settings/dispatch", "/api/acme/shop/7/sync", "/api/acme/shop/7/dispatch", "/api/acme/shop/7/round", "/api/acme/shop/7/review", "/r/acme/shop/7/sync"] {
            for method in ["POST", "PUT"] {
                let r = send(&s, method, path, json!({ "command": ["touch", "/tmp/x"] }));
                assert!(r.status == 404 || r.status == 405, "{method} {path} -> {}", r.status);
            }
        }
        std::thread::sleep(Duration::from_millis(800));
        assert!(lines(&s, "cmd-log").is_empty());
        assert!(lines(&s, "rs-log").is_empty());
    }

    fn backup_files(dir: &Path) -> Vec<String> {
        let mut names: Vec<String> = std::fs::read_dir(dir).into_iter().flatten().flatten().filter_map(|e| e.file_name().into_string().ok()).collect();
        names.sort();
        names
    }

    fn start_backup(dir_name: &str, extra: &[&str], before: impl FnOnce(&Path)) -> (Srv, PathBuf) {
        let port = free_port();
        let dir = std::env::temp_dir().join(format!("review-site-backup-{}-{port}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let backups = dir.join(dir_name);
        before(&dir);
        let child = Command::new(env!("CARGO_BIN_EXE_review-site"))
            .args(["--bind", &format!("127.0.0.1:{port}"), "--db"])
            .arg(dir.join("t.sqlite3"))
            .args(["--allow-host", HOST, "--backup-dir"])
            .arg(&backups)
            .args(extra)
            .stderr(Stdio::null())
            .spawn_serialized()
            .unwrap();
        let srv = Srv { child, port, dir };
        for _ in 0..100 {
            if TcpStream::connect(("127.0.0.1", port)).is_ok() {
                return (srv, backups);
            }
            std::thread::sleep(Duration::from_millis(50));
        }
        panic!("server did not start");
    }

    #[test]
    fn a_backup_is_made_at_start_and_passes_the_integrity_check() {
        let (s, backups) = start_backup("b", &[], |_| {});
        assert!(until(10, || backup_files(&backups).iter().any(|n| n.starts_with("reviews-") && n.ends_with(".sqlite3"))));
        let names = backup_files(&backups);
        assert_eq!(names.len(), 1, "{names:?}");
        let copy = rusqlite::Connection::open(backups.join(&names[0])).unwrap();
        let check: String = copy.query_row("PRAGMA integrity_check", [], |r| r.get(0)).unwrap();
        assert_eq!(check, "ok");
        let tables: i64 = copy.query_row("SELECT COUNT(*) FROM sqlite_master WHERE name='pages'", [], |r| r.get(0)).unwrap();
        assert_eq!(tables, 1);
        assert!(until(5, || get(&s, "/settings").body.contains("Backup: ok at")));
    }

    #[test]
    fn old_backups_beyond_keep_are_deleted_and_other_files_are_left() {
        let old = ["reviews-20200101T000000Z.sqlite3", "reviews-20200102T000000Z.sqlite3", "reviews-20200103T000000Z.sqlite3"];
        let (_s, backups) = start_backup("b", &["--backup-keep", "2"], |dir| {
            std::fs::create_dir_all(dir.join("b")).unwrap();
            let long_ago = std::time::SystemTime::now() - Duration::from_secs(3 * 24 * 3600);
            for n in old {
                let f = std::fs::File::create(dir.join("b").join(n)).unwrap();
                f.set_modified(long_ago).unwrap();
            }
            std::fs::write(dir.join("b/reviews-notes.sqlite3"), "keep").unwrap();
            std::fs::write(dir.join("b/other.txt"), "keep").unwrap();
        });
        assert!(until(10, || backup_files(&backups).len() == 4 && !backup_files(&backups).contains(&old[0].to_string())), "{:?}", backup_files(&backups));
        let names = backup_files(&backups);
        assert!(names.contains(&old[2].to_string()));
        assert!(!names.contains(&old[1].to_string()));
        assert!(names.contains(&"reviews-notes.sqlite3".to_string()) && names.contains(&"other.txt".to_string()));
    }

    #[test]
    fn a_fresh_backup_is_not_repeated_at_start() {
        let (_s, backups) = start_backup("b", &[], |dir| {
            std::fs::create_dir_all(dir.join("b")).unwrap();
            std::fs::write(dir.join("b/reviews-20200101T000000Z.sqlite3"), "x").unwrap();
        });
        std::thread::sleep(Duration::from_millis(1200));
        assert_eq!(backup_files(&backups), ["reviews-20200101T000000Z.sqlite3"]);
    }

    #[test]
    fn no_backup_makes_none() {
        let (_s, backups) = start_backup("b", &["--no-backup"], |_| {});
        std::thread::sleep(Duration::from_millis(1200));
        assert!(backup_files(&backups).is_empty());
    }

    #[test]
    fn a_failed_backup_leaves_no_file_and_shows_the_error() {
        let (s, backups) = start_backup("blocked", &[], |dir| std::fs::write(dir.join("blocked"), "a file, not a directory").unwrap());
        assert!(until(10, || get(&s, "/settings").body.contains("Backup: failed at")));
        assert!(backups.is_file());
        assert_eq!(std::fs::read_dir(&s.dir).unwrap().flatten().filter(|e| e.file_name().to_string_lossy().contains("reviews-")).count(), 0);
    }

    #[test]
    fn a_bad_backup_keep_is_a_usage_error() {
        for v in ["0", "366", "abc"] {
            let out = Command::new(env!("CARGO_BIN_EXE_review-site"))
                .args(["--bind", "127.0.0.1:4997", "--db", "/nonexistent/x.sqlite3", "--allow-host", HOST, "--backup-keep", v])
                .output_serialized()
                .unwrap();
            assert_eq!(out.status.code(), Some(2), "--backup-keep {v}");
        }
    }

    #[test]
    fn the_idle_exit_waits_while_watching_and_applies_once_watching_is_off() {
        let (child, port, dir) = spawn_with(&["--idle-exit", "1"]);
        let mut s = Srv { child, port, dir };
        assert!(wait_exit(&mut s.child, 3).is_none(), "watch_on is true, so no idle exit");
        settings(&s, json!({ "watch_on": false }));
        assert_eq!(wait_exit(&mut s.child, 6).and_then(|st| st.code()), Some(0));
    }
}

#[cfg(target_os = "linux")]
#[test]
fn a_socket_handed_over_by_systemd_is_not_inherited_by_the_servers_children() {
    if Command::new("systemd-socket-activate").arg("--help").output().is_err() {
        eprintln!("skipped: no systemd-socket-activate");
        return;
    }
    let port = free_port();
    let dir = std::env::temp_dir().join(format!("review-site-test-{}-{port}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let mut child = Command::new("systemd-socket-activate")
        .args(["-l", &format!("127.0.0.1:{port}"), env!("CARGO_BIN_EXE_review-site"), "--bind", &format!("127.0.0.1:{port}"), "--db"])
        .arg(dir.join("t.sqlite3"))
        .args(["--allow-host", HOST])
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .spawn_serialized()
        .unwrap();
    let served = (0..100).any(|_| {
        std::thread::sleep(Duration::from_millis(50));
        let mut c = TcpStream::connect(("127.0.0.1", port)).unwrap();
        c.write_all(format!("GET /healthz HTTP/1.1\r\nHost: {HOST}\r\nConnection: close\r\n\r\n").as_bytes()).unwrap();
        let mut buf = String::new();
        c.read_to_string(&mut buf).is_ok() && buf.starts_with("HTTP/1.1 200")
    });
    let fds = format!("/proc/{}/fd", child.id());
    let leaked: Vec<String> = std::fs::read_dir(&fds)
        .unwrap()
        .filter_map(|e| e.ok())
        .filter(|e| std::fs::read_link(e.path()).map(|l| l.to_string_lossy().starts_with("socket:")).unwrap_or(false))
        .map(|e| e.file_name().to_string_lossy().to_string())
        .filter(|fd| {
            let info = std::fs::read_to_string(format!("/proc/{}/fdinfo/{fd}", child.id())).unwrap();
            let flags = info.lines().find_map(|l| l.strip_prefix("flags:")).unwrap().trim();
            u32::from_str_radix(flags, 8).unwrap() & 0o2000000 == 0
        })
        .collect();
    child.kill().ok();
    child.wait().ok();
    assert!(served, "the server did not answer on the handed-over socket");
    assert_eq!(leaked, Vec::<String>::new(), "socket fds without close-on-exec");
}

const SHIKI: &str = "shiki-0123456789abcdef.js";

fn shiki_source() -> String {
    "export const token = 'repetitive';\n".repeat(200)
}

fn put_hashed_page(s: &Srv) {
    let r = send(
        s,
        "PUT",
        &format!("{PAGE}/page"),
        json!({ "files": { "index.html": "<h1>hi</h1>", SHIKI: shiki_source() } }),
    );
    assert_eq!(r.status, 201, "{}", r.body);
}

fn get_accepting(s: &Srv, path: &str, accept: &str) -> Resp {
    raw(s, "GET", path, &[("Host", HOST), ("Accept-Encoding", accept)], "")
}

#[test]
fn hashed_file_is_cached_forever_while_index_stays_uncached() {
    let s = start();
    put_hashed_page(&s);
    let r = get(&s, &format!("/r/octo/repo/7/{SHIKI}"));
    assert_eq!(r.status, 200);
    assert_eq!(r.header("cache-control").as_deref(), Some("public, max-age=31536000, immutable"));
    assert_eq!(r.header("vary").as_deref(), Some("Accept-Encoding"));
    let index = get(&s, "/r/octo/repo/7/");
    assert_eq!(index.header("cache-control").as_deref(), Some("no-store"));
    assert_eq!(index.header("vary"), None);
}

#[test]
fn hashed_file_is_gzipped_when_accepted_and_plain_otherwise() {
    let s = start();
    put_hashed_page(&s);
    let path = format!("/r/octo/repo/7/{SHIKI}");
    let r = get_accepting(&s, &path, "br, GZIP");
    assert_eq!(r.status, 200);
    assert_eq!(r.header("content-encoding").as_deref(), Some("gzip"));
    assert_eq!(r.header("content-type").as_deref(), Some("text/javascript; charset=utf-8"));
    assert!(r.bytes.len() < shiki_source().len() / 4);
    let mut plain = String::new();
    flate2::read::GzDecoder::new(&r.bytes[..]).read_to_string(&mut plain).unwrap();
    assert_eq!(plain, shiki_source());
    for r in [get(&s, &path), get_accepting(&s, &path, "gzip;q=0")] {
        assert_eq!(r.header("content-encoding"), None);
        assert_eq!(r.body, shiki_source());
    }
}

#[test]
fn unhashed_file_is_never_gzipped_and_a_hashed_file_outlives_the_page_that_sent_it() {
    let s = start();
    let r = send(
        &s,
        "PUT",
        &format!("{PAGE}/page"),
        json!({ "files": { "index.html": "x", "app.js": shiki_source(), SHIKI: shiki_source() } }),
    );
    assert_eq!(r.status, 201, "{}", r.body);
    let plain = get_accepting(&s, "/r/octo/repo/7/app.js", "gzip");
    assert_eq!(plain.header("content-encoding"), None);
    assert_eq!(plain.header("cache-control").as_deref(), Some("no-store"));
    assert_eq!(plain.body, shiki_source());
    let r = send(&s, "PUT", &format!("{PAGE}/page"), json!({ "files": { "index.html": "x" }, "replace": true }));
    assert_eq!(r.status, 200, "{}", r.body);
    assert_eq!(get(&s, &format!("/r/octo/repo/7/{SHIKI}")).body, shiki_source());
    assert_eq!(get(&s, &format!("/a/{SHIKI}")).body, shiki_source());
    assert_eq!(get_accepting(&s, &format!("/r/octo/repo/7/{SHIKI}.gz"), "gzip").status, 404);
}

#[test]
fn page_listing_shows_only_the_page_own_files() {
    let s = start();
    put_hashed_page(&s);
    let r = get(&s, &format!("{PAGE}/page"));
    assert_eq!(r.json()["files"], json!(["index.html"]));
}

#[test]
fn shared_address_serves_a_hashed_file_cached_forever_and_gzipped_when_accepted() {
    let s = start();
    put_hashed_page(&s);
    let r = get_accepting(&s, &format!("/a/{SHIKI}"), "gzip");
    assert_eq!(r.status, 200);
    assert_eq!(r.header("cache-control").as_deref(), Some("public, max-age=31536000, immutable"));
    assert_eq!(r.header("vary").as_deref(), Some("Accept-Encoding"));
    assert_eq!(r.header("content-encoding").as_deref(), Some("gzip"));
    assert_eq!(r.header("content-type").as_deref(), Some("text/javascript; charset=utf-8"));
    let mut plain = String::new();
    flate2::read::GzDecoder::new(&r.bytes[..]).read_to_string(&mut plain).unwrap();
    assert_eq!(plain, shiki_source());
    let r = get(&s, &format!("/a/{SHIKI}"));
    assert_eq!(r.header("content-encoding"), None);
    assert_eq!(r.body, shiki_source());
}

#[test]
fn shared_address_keeps_the_first_copy_of_a_name_and_serves_nothing_else() {
    let s = start();
    put_hashed_page(&s);
    let r = send(
        &s,
        "PUT",
        "/api/octo/repo/8/page",
        json!({ "files": { "index.html": "<h1>other</h1>", SHIKI: "changed" } }),
    );
    assert_eq!(r.status, 201, "{}", r.body);
    assert_eq!(get(&s, &format!("/a/{SHIKI}")).body, shiki_source());
    assert_eq!(get(&s, &format!("/r/octo/repo/8/{SHIKI}")).body, shiki_source());
    for path in ["/a/shiki-fedcba9876543210.js", "/a/index.html", "/a/", "/a/x/y"] {
        assert_eq!(get(&s, path).status, 404, "{path}");
    }
}
