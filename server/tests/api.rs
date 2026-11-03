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

fn start() -> Srv {
    let port = TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
    let dir = std::env::temp_dir().join(format!("review-site-test-{}-{port}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let child = Command::new(env!("CARGO_BIN_EXE_review-site"))
        .args(["--bind", &format!("127.0.0.1:{port}"), "--db"])
        .arg(dir.join("t.sqlite3"))
        .args(["--allow-host", HOST, "--threads", "2"])
        .stderr(Stdio::null())
        .spawn()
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
    let text = String::from_utf8_lossy(&buf).to_string();
    let (head, body) = text.split_once("\r\n\r\n").unwrap();
    let status = head.split(' ').nth(1).unwrap().parse().unwrap();
    Resp { status, head: head.to_string(), body: body.to_string() }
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
            .output()
            .unwrap();
        assert_eq!(out.status.code(), Some(2));
        assert!(!out.stderr.is_empty());
    }
}

fn spawn_with(extra: &[&str]) -> (Child, u16, std::path::PathBuf) {
    let port = TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
    let dir = std::env::temp_dir().join(format!("review-site-test-{}-{port}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let child = Command::new(env!("CARGO_BIN_EXE_review-site"))
        .args(["--bind", &format!("127.0.0.1:{port}"), "--db"])
        .arg(dir.join("t.sqlite3"))
        .args(["--allow-host", HOST])
        .args(extra)
        .stderr(Stdio::null())
        .spawn()
        .unwrap();
    for _ in 0..100 {
        if TcpStream::connect(("127.0.0.1", port)).is_ok() {
            return (child, port, dir);
        }
        std::thread::sleep(Duration::from_millis(50));
    }
    panic!("server did not start");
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
    let (mut child, _port, dir) = spawn_with(&["--idle-exit", "1"]);
    let st = wait_exit(&mut child, 6);
    let _ = child.kill();
    let _ = std::fs::remove_dir_all(&dir);
    assert_eq!(st.and_then(|s| s.code()), Some(0), "the server should exit 0 after 1 idle second");
}

#[test]
fn a_request_resets_the_idle_clock() {
    let (mut child, port, dir) = spawn_with(&["--idle-exit", "2"]);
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
            .output()
            .unwrap();
        assert_eq!(out.status.code(), Some(2), "--idle-exit {v}");
    }
}

fn thread_count(extra: &[&str]) -> u32 {
    let (mut child, _port, dir) = spawn_with(extra);
    std::thread::sleep(Duration::from_millis(300));
    let status = std::fs::read_to_string(format!("/proc/{}/status", child.id())).unwrap_or_default();
    let _ = child.kill();
    let _ = child.wait();
    let _ = std::fs::remove_dir_all(&dir);
    status.lines().find_map(|l| l.strip_prefix("Threads:")).and_then(|v| v.trim().parse().ok()).expect("Threads line (Linux)")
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

#[test]
fn dashboard_lists_review_pages() {
    let s = start();
    let empty = get(&s, "/");
    assert_eq!(empty.status, 200);
    assert!(empty.header("Content-Type").unwrap().starts_with("text/html"));
    assert!(empty.body.contains("No review pages yet."));

    let page = |key: &str| {
        let r = send(&s, "PUT", &format!("/api/{key}/page"), json!({ "files": { "index.html": "x" } }));
        assert_eq!(r.status, 201, "{}", r.body);
    };
    let doc = |key: &str, collection: &str, id: &str, data: Value| {
        let r = send(&s, "POST", &format!("/api/{key}/write"), json!({ "ops": [{ "op": "set", "collection": collection, "id": id, "data": data }] }));
        assert_eq!(r.status, 200, "{}", r.body);
    };
    let meta = |title: &str, head: &str, built: &str| {
        json!({ "built_at": built, "pr": { "title": title, "author": "al", "head_sha": head } })
    };
    page("octo/repo/7");
    doc("octo/repo/7", "review", "meta", meta("<b>Open one</b>", "aaa", "2026-01-02T00:00:00Z"));
    doc("octo/repo/7", "github", "snapshot", json!({ "head_sha": "bbb", "pr_state": "OPEN", "pending_review": { "comment_count": 3 } }));
    doc("octo/repo/7", "findings", "f1", json!({ "decision": "keep" }));
    doc("octo/repo/7", "findings", "f2", json!({ "decision": "dropped" }));
    page("octo/repo/8");
    doc("octo/repo/8", "review", "meta", meta("Merged one", "ccc", "2026-02-01T00:00:00Z"));
    doc("octo/repo/8", "github", "snapshot", json!({ "head_sha": "ccc", "pr_state": "MERGED" }));
    page("octo/repo/9");
    doc("octo/repo/9", "review", "meta", meta("Newer open", "ddd", "2026-03-01T00:00:00Z"));
    page("octo/repo/10");

    let body = get(&s, "/").body;
    assert!(body.contains("&lt;b&gt;Open one&lt;/b&gt;") && !body.contains("<b>Open one"));
    assert!(body.contains("href=\"/r/octo/repo/7/\"") && body.contains("1 findings") && body.contains("3 pending comments"));
    assert!(body.contains("head moved since this review"));
    assert!(body.contains("https://github.com/octo/repo/pull/7"));
    assert!(!body.contains("/r/octo/repo/10/") && !body.contains("Other pages"));
    let pos = |needle: &str| body.find(needle).unwrap_or_else(|| panic!("missing {needle}"));
    assert!(pos("Newer open") < pos("Open one") && pos("Open one") < pos("Merged one"));

    let entry_page = |key: &str, entry: Value| {
        page(key);
        doc(key, "dashboard", "entry", entry);
    };
    entry_page("team/old/1", json!({ "section": "Stacks", "group": "old", "title": "Old <i>one</i>", "subtitle": "commit 1 · +5 -2", "status": "", "link": "" }));
    entry_page("team/new/2", json!({ "section": "Stacks", "group": "new", "title": "Second", "subtitle": "commit 2 · +5 -2", "status": "applied", "link": "https://github.com/octo/repo/pull/9" }));
    entry_page("team/new/1", json!({ "section": "Stacks", "group": "new", "title": "First", "subtitle": "commit 1 · +5 -2", "status": "draft saved", "link": "javascript:alert(1)" }));
    entry_page("team/loose/1", json!({ "title": "No section or group" }));
    page("team/empty/1");
    let body = get(&s, "/").body;
    assert!(body.contains("<h2>Stacks</h2>") && body.contains("<h2>Other pages</h2>"));
    assert!(!body.contains("href=\"/r/team/empty/1/\""));
    assert!(body.contains("Old &lt;i&gt;one&lt;/i&gt;") && !body.contains("<i>one"));
    assert!(body.contains("commit 1 · +5 -2 · draft saved") && body.contains("commit 2 · +5 -2 · applied"));
    assert!(body.contains("href=\"https://github.com/octo/repo/pull/9\"") && !body.contains("javascript:"));
    assert!(body.contains("href=\"/r/team/loose/1/\"") && body.contains("No section or group"));
    let pos = |needle: &str| body.find(needle).unwrap_or_else(|| panic!("missing {needle}"));
    assert!(pos("<h3>new") < pos("<h3>old") && pos("First") < pos("Second"));
    assert!(pos("Merged one") < pos("<h2>Stacks</h2>"));
    assert_eq!(get(&s, "/?x=1").status, 200);
    assert_eq!(raw(&s, "GET", "/", &[("Host", "evil.test")], "").status, 403);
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
    assert_eq!(v["settings"], json!({ "repro_on_request": true, "repro_attempts": 2, "repro_eager": false }));
    assert_eq!(v["defaults"], v["settings"]);
    let w = send(&s, "PUT", "/api/settings", json!({ "settings": { "repro_on_request": false, "repro_attempts": 4, "repro_eager": true }, "if_version": 0 }));
    assert_eq!(w.status, 200, "{}", w.body);
    assert_eq!(w.json()["version"], 1);
    let again = get(&s, "/api/settings").json();
    assert_eq!(again["version"], 1);
    assert_eq!(again["settings"], json!({ "repro_on_request": false, "repro_attempts": 4, "repro_eager": true }));
    assert_eq!(again["defaults"]["repro_attempts"], 2);
}

#[test]
fn settings_stale_version_is_refused() {
    let s = start();
    let body = json!({ "settings": { "repro_on_request": true, "repro_attempts": 3, "repro_eager": false } });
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
    let ok = json!({ "repro_on_request": true, "repro_attempts": 2, "repro_eager": false });
    let cases = vec![
        json!({ "repro_on_request": true, "repro_attempts": 2, "repro_eager": false, "extra": 1 }),
        json!({ "repro_on_request": true, "repro_attempts": 0, "repro_eager": false }),
        json!({ "repro_on_request": true, "repro_attempts": 6, "repro_eager": false }),
        json!({ "repro_on_request": true, "repro_attempts": 2.5, "repro_eager": false }),
        json!({ "repro_on_request": true, "repro_attempts": "2", "repro_eager": false }),
        json!({ "repro_on_request": "yes", "repro_attempts": 2, "repro_eager": false }),
        json!({ "repro_on_request": true, "repro_attempts": 2 }),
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
    let body = json!({ "settings": { "repro_on_request": false, "repro_attempts": 2, "repro_eager": false } }).to_string();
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
        cmd.spawn().unwrap()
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
