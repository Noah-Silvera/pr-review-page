use super::{html_escape, open_db, repo_part_ok, setting_bool, setting_int, utc_now, ISO, STAMP};
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};
use std::collections::VecDeque;
use std::fs::{self, OpenOptions};
use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, Instant, SystemTime};

const SYNC_TIMEOUT: Duration = Duration::from_secs(600);
const GH_TIMEOUT: Duration = Duration::from_secs(60);
const LOG_KEEP: Duration = Duration::from_secs(30 * 24 * 3600);

type R<T> = Result<T, Box<dyn std::error::Error>>;

pub struct Config {
    pub state_dir: Option<PathBuf>,
    pub gh: String,
    pub gh_timeout: Duration,
    pub interval: Duration,
    pub round_settle: Duration,
    pub review_settle: Duration,
    pub repos: Vec<(String, String)>,
    pub sync: Option<Vec<String>>,
    pub round_status: Option<Vec<String>>,
    pub review: Option<Vec<String>>,
    pub round: Option<Vec<String>>,
}

impl Default for Config {
    fn default() -> Self {
        Config { state_dir: None, gh: "gh".into(), gh_timeout: GH_TIMEOUT, interval: Duration::from_secs(300), round_settle: Duration::from_secs(1800), review_settle: Duration::from_secs(1800), repos: Vec::new(), sync: None, round_status: None, review: None, round: None }
    }
}

struct Cmd {
    flag: &'static str,
    argv: Option<Vec<String>>,
    warned: AtomicBool,
}

impl Cmd {
    fn new(flag: &'static str, argv: Option<Vec<String>>) -> Cmd {
        Cmd { flag, argv, warned: AtomicBool::new(false) }
    }

    fn enabled(&self) -> bool {
        if self.argv.is_none() && !self.warned.swap(true, Ordering::Relaxed) {
            eprintln!("no {} given: that action is off", self.flag);
        }
        self.argv.is_some()
    }

    fn expand(&self, key: &str) -> Option<Vec<String>> {
        let mut parts = key.split('/');
        let (owner, repo, number) = (parts.next()?, parts.next()?, parts.next()?);
        let url = format!("https://github.com/{owner}/{repo}/pull/{number}");
        let fill = |s: &String| s.replace("{key}", key).replace("{owner}", owner).replace("{repo}", repo).replace("{number}", number).replace("{url}", &url);
        self.argv.as_ref().map(|a| a.iter().map(fill).collect())
    }
}

struct Shared {
    state: PathBuf,
    gh: String,
    gh_timeout: Duration,
    interval: Duration,
    round_settle: Duration,
    review_settle: Duration,
    repos: Vec<(String, String)>,
    sync: Cmd,
    round_status: Cmd,
    review: Cmd,
    round: Cmd,
}

#[derive(Clone, Copy, PartialEq)]
enum Kind {
    Review,
    Round,
}

impl Kind {
    fn name(self) -> &'static str {
        match self {
            Kind::Review => "review",
            Kind::Round => "round",
        }
    }
}

#[derive(Clone, PartialEq)]
struct Job {
    key: String,
    kind: Kind,
}

struct Queue {
    jobs: VecDeque<Job>,
    running: Option<Job>,
}

pub struct Dispatcher {
    q: Mutex<Queue>,
    cv: Condvar,
}

impl Dispatcher {
    fn enqueue(&self, job: Job) -> bool {
        let mut q = self.q.lock().unwrap();
        if q.jobs.contains(&job) || q.running.as_ref() == Some(&job) {
            return false;
        }
        q.jobs.push_back(job);
        self.cv.notify_one();
        true
    }

    fn next(&self) -> Job {
        let mut q = self.q.lock().unwrap();
        loop {
            if let Some(job) = q.jobs.pop_front() {
                q.running = Some(job.clone());
                return job;
            }
            q = self.cv.wait(q).unwrap();
        }
    }

    fn done(&self) {
        self.q.lock().unwrap().running = None;
    }

    fn queued(&self, kind: Kind) -> i64 {
        let q = self.q.lock().unwrap();
        (q.jobs.iter().chain(q.running.iter()).filter(|j| j.kind == kind).count()) as i64
    }

    pub fn busy(&self) -> bool {
        let q = self.q.lock().unwrap();
        !q.jobs.is_empty() || q.running.is_some()
    }
}

pub fn start(cfg: Config, db: &str) -> Arc<Dispatcher> {
    let state = cfg.state_dir.unwrap_or_else(|| Path::new(db).parent().unwrap_or(Path::new(".")).to_path_buf());
    let shared = Arc::new(Shared {
        state,
        gh: cfg.gh,
        gh_timeout: cfg.gh_timeout,
        interval: cfg.interval,
        round_settle: cfg.round_settle,
        review_settle: cfg.review_settle,
        repos: cfg.repos,
        sync: Cmd::new("--sync-command", cfg.sync),
        round_status: Cmd::new("--round-status-command", cfg.round_status),
        review: Cmd::new("--review-command", cfg.review),
        round: Cmd::new("--round-command", cfg.round),
    });
    let disp = Arc::new(Dispatcher { q: Mutex::new(Queue { jobs: VecDeque::new(), running: None }), cv: Condvar::new() });
    match (open_db(db), open_db(db)) {
        (Ok(for_worker), Ok(for_watch)) => {
            if let Err(e) = migrate(&for_watch) {
                eprintln!("watch: cannot upgrade watch_seen: {e}");
            }
            let (s, d) = (shared.clone(), disp.clone());
            std::thread::spawn(move || worker(&s, &for_worker, &d));
            let (s, d) = (shared, disp.clone());
            std::thread::spawn(move || loop {
                tick(&s, &for_watch, &d);
                std::thread::sleep(s.interval);
            });
        }
        (Err(e), _) | (_, Err(e)) => eprintln!("watch: cannot open database {db}: {e}"),
    }
    disp
}

fn started_today(conn: &Connection, kind: Kind, finished_only: bool) -> i64 {
    let sql = if finished_only {
        "SELECT COUNT(*) FROM dispatches WHERE kind=?1 AND date(started_at)=date('now') AND finished_at IS NOT NULL"
    } else {
        "SELECT COUNT(*) FROM dispatches WHERE kind=?1 AND date(started_at)=date('now')"
    };
    conn.query_row(sql, [kind.name()], |r| r.get(0)).unwrap_or(0)
}

fn day_cap(conn: &Connection, kind: Kind) -> i64 {
    let key = match kind {
        Kind::Review => "dispatch_reviews_per_day",
        Kind::Round => "dispatch_rounds_per_day",
    };
    setting_int(conn, key).unwrap_or(0)
}

fn cap_reached(conn: &Connection, disp: &Dispatcher, kind: Kind) -> bool {
    let cap = day_cap(conn, kind);
    cap > 0 && started_today(conn, kind, true) + disp.queued(kind) >= cap
}

fn migrate(conn: &Connection) -> rusqlite::Result<()> {
    let columns: Vec<String> = conn.prepare("SELECT name FROM pragma_table_info('watch_seen')")?.query_map([], |r| r.get(0))?.collect::<Result<_, _>>()?;
    for column in ["state", "last_checked_at"] {
        if !columns.iter().any(|c| c == column) {
            conn.execute(&format!("ALTER TABLE watch_seen ADD COLUMN {column} TEXT"), [])?;
        }
    }
    if !columns.iter().any(|c| c == "round_pending_at") {
        conn.execute("ALTER TABLE watch_seen ADD COLUMN round_pending_at INTEGER", [])?;
    }
    if !columns.iter().any(|c| c == "requested") {
        conn.execute("ALTER TABLE watch_seen ADD COLUMN requested TEXT", [])?;
    }
    Ok(())
}

fn now_ms() -> i64 {
    SystemTime::now().duration_since(SystemTime::UNIX_EPOCH).map_or(0, |d| d.as_millis() as i64)
}

fn record_watch(conn: &Connection, errors: &[String]) {
    let joined = (!errors.is_empty()).then(|| errors.join("; "));
    let saved = conn.execute(
        "INSERT INTO watch_status(id, at, ok, error) VALUES(1, ?1, ?2, ?3) ON CONFLICT(id) DO UPDATE SET at=?1, ok=?2, error=?3",
        params![utc_now(conn, ISO), errors.is_empty() as i64, joined],
    );
    if let Err(e) = saved {
        eprintln!("watch: cannot record the tick: {e}");
    }
}

fn tick(sh: &Shared, conn: &Connection, disp: &Dispatcher) {
    if setting_bool(conn, "watch_on") != Some(true) {
        return;
    }
    let mut errors = Vec::new();
    let keys: Vec<String> = match conn.prepare("SELECT key FROM pages ORDER BY key").and_then(|mut st| st.query_map([], |r| r.get(0)).and_then(|rows| rows.collect())) {
        Ok(k) => k,
        Err(e) => return eprintln!("watch: cannot list pages: {e}"),
    };
    for key in keys {
        if let Err(e) = check_page(sh, conn, disp, &key) {
            eprintln!("watch {key}: {e}");
            errors.push(format!("{key}: {e}"));
        }
    }
    for (owner, repo) in &sh.repos {
        if let Err(e) = check_repo(sh, conn, disp, owner, repo) {
            eprintln!("watch {owner}/{repo}: {e}");
            errors.push(format!("{owner}/{repo}: {e}"));
        }
    }
    record_watch(conn, &errors);
    prune_logs(sh, conn);
}

fn prune_logs(sh: &Shared, conn: &Connection) {
    let running: Vec<String> = conn
        .prepare("SELECT log FROM dispatches WHERE finished_at IS NULL AND log IS NOT NULL")
        .and_then(|mut st| st.query_map([], |r| r.get(0)).and_then(|rows| rows.collect()))
        .unwrap_or_default();
    let Some(cutoff) = SystemTime::now().checked_sub(LOG_KEEP) else {
        return;
    };
    for entry in fs::read_dir(sh.state.join("dispatch")).into_iter().flatten().flatten() {
        let path = entry.path();
        let old = entry.metadata().ok().filter(|m| m.is_file()).and_then(|m| m.modified().ok()).is_some_and(|t| t < cutoff);
        if old && path.extension().is_some_and(|e| e == "log") && !running.contains(&path.display().to_string()) {
            if let Err(e) = fs::remove_file(&path) {
                eprintln!("watch: cannot remove {}: {e}", path.display());
            }
        }
    }
}

fn gh_json(sh: &Shared, args: &[&str]) -> R<Value> {
    let mut child = Command::new(&sh.gh).args(args).stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::piped()).spawn()?;
    let drain = |pipe: Option<Box<dyn Read + Send>>| {
        std::thread::spawn(move || {
            let mut buf = Vec::new();
            if let Some(mut p) = pipe {
                let _ = p.read_to_end(&mut buf);
            }
            buf
        })
    };
    let stdout = drain(child.stdout.take().map(|p| Box::new(p) as Box<dyn Read + Send>));
    let stderr = drain(child.stderr.take().map(|p| Box::new(p) as Box<dyn Read + Send>));
    let started = Instant::now();
    let status = loop {
        if let Some(status) = child.try_wait()? {
            break status;
        }
        if started.elapsed() > sh.gh_timeout {
            let _ = child.kill();
            let _ = child.wait();
            return Err(format!("gh {} timed out after {:?}", args.join(" "), sh.gh_timeout).into());
        }
        std::thread::sleep(Duration::from_millis(20));
    };
    let (out, err) = (stdout.join().unwrap_or_default(), stderr.join().unwrap_or_default());
    if !status.success() {
        let why = String::from_utf8_lossy(&err);
        return Err(format!("gh {}: {} {}", args.join(" "), status, why.trim().chars().take(200).collect::<String>()).into());
    }
    Ok(serde_json::from_slice(&out)?)
}

fn requested_reviewers(pull: &Value) -> Option<String> {
    let people = pull["requested_reviewers"].as_array()?;
    if pull["requested_teams"].as_array().is_some_and(|t| !t.is_empty()) {
        return None;
    }
    Some(json!(people.iter().filter_map(|p| p["login"].as_str()).collect::<Vec<_>>()).to_string())
}

fn check_page(sh: &Shared, conn: &Connection, disp: &Dispatcher, key: &str) -> R<()> {
    let parts: Vec<&str> = key.split('/').collect();
    let [owner, repo, number] = parts[..] else {
        return Ok(());
    };
    if !repo_part_ok(owner) || !repo_part_ok(repo) || number.is_empty() || !number.bytes().all(|b| b.is_ascii_digit()) {
        return Ok(());
    }
    let settled: bool = conn
        .query_row(
            "SELECT COALESCE(state <> 'open' AND last_checked_at > strftime(?2, 'now', '-24 hours'), 0) FROM watch_seen WHERE key=?1",
            params![key, ISO],
            |r| r.get(0),
        )
        .optional()?
        .unwrap_or(false);
    if settled {
        return Ok(());
    }
    let pull = gh_json(sh, &["api", &format!("repos/{owner}/{repo}/pulls/{number}")])?;
    let updated = pull["updated_at"].as_str().ok_or("no updated_at in the pull request")?;
    let head = pull.pointer("/head/sha").and_then(Value::as_str).ok_or("no head.sha in the pull request")?;
    let open = pull["state"].as_str() == Some("open");
    let seen: Option<(String, String)> = conn
        .query_row("SELECT updated_at, head_sha FROM watch_seen WHERE key=?1", [key], |r| Ok((r.get(0)?, r.get(1)?)))
        .optional()?;
    let changed = seen.is_some_and(|(u, h)| u != updated || h != head);
    conn.execute(
        "INSERT INTO watch_seen(key, updated_at, head_sha, state, last_checked_at, requested) VALUES(?1, ?2, ?3, ?4, ?5, ?6) ON CONFLICT(key) DO UPDATE SET updated_at=?2, head_sha=?3, state=?4, last_checked_at=?5, requested=?6",
        params![key, updated, head, pull["state"].as_str().unwrap_or("open"), utc_now(conn, ISO), requested_reviewers(&pull)],
    )?;
    let mut problem = None;
    if changed && sh.sync.enabled() {
        match run_logged(sh, conn, &sh.sync, "sync", key, Some(SYNC_TIMEOUT)) {
            Ok(Some(0)) => {}
            Ok(code) => problem = Some(format!("sync exited {}", code.map_or("by signal".to_string(), |c| c.to_string()))),
            Err(e) => problem = Some(format!("sync: {e}")),
        }
    }
    let rounds_on = open && setting_bool(conn, "dispatch_on") == Some(true) && setting_bool(conn, "dispatch_rounds") == Some(true) && sh.round_status.enabled() && sh.round.enabled();
    if !rounds_on {
        conn.execute("UPDATE watch_seen SET round_pending_at=NULL WHERE key=?1", [key])?;
        return problem.map_or(Ok(()), |p| Err(p.into()));
    }
    if changed {
        conn.execute("UPDATE watch_seen SET round_pending_at=?2 WHERE key=?1", params![key, now_ms()])?;
    }
    let pending: Option<i64> = conn.query_row("SELECT round_pending_at FROM watch_seen WHERE key=?1", [key], |r| r.get(0))?;
    if pending.is_some_and(|at| now_ms() - at >= sh.round_settle.as_millis() as i64) && !cap_reached(conn, disp, Kind::Round) {
        match run_logged(sh, conn, &sh.round_status, "round-status", key, Some(SYNC_TIMEOUT)) {
            Ok(Some(0)) => {
                disp.enqueue(Job { key: key.to_string(), kind: Kind::Round });
                conn.execute("UPDATE watch_seen SET round_pending_at=NULL WHERE key=?1", [key])?;
            }
            Ok(Some(1)) => {
                conn.execute("UPDATE watch_seen SET round_pending_at=NULL WHERE key=?1", [key])?;
            }
            Ok(code) => problem = Some(format!("could not check whether a round is due: {}", code.map_or("signal".to_string(), |c| format!("exit {c}")))),
            Err(e) => problem = Some(format!("could not check whether a round is due: {e}")),
        }
    }
    problem.map_or(Ok(()), |p| Err(p.into()))
}

fn check_repo(sh: &Shared, conn: &Connection, disp: &Dispatcher, owner: &str, repo: &str) -> R<()> {
    let query = format!("q=is:pr is:open review-requested:@me repo:{owner}/{repo}");
    let found = gh_json(sh, &["api", "-X", "GET", "search/issues", "-f", &query, "-f", "per_page=100"])?;
    let items = found["items"].as_array().ok_or("no items in the search result")?;
    let requested: Vec<String> = items.iter().filter_map(|i| i["number"].as_u64()).map(|n| format!("{owner}/{repo}/{n}")).collect();
    let prefix = format!("{owner}/{repo}/");
    let waiting: Vec<String> = conn.prepare("SELECT key FROM review_requested")?.query_map([], |r| r.get(0))?.collect::<Result<_, _>>()?;
    for gone in waiting.iter().filter(|k| k.starts_with(&prefix) && !requested.contains(k)) {
        conn.execute("DELETE FROM review_requested WHERE key=?1", [gone])?;
    }
    for key in requested {
        let known = conn.query_row(
            "SELECT EXISTS(SELECT 1 FROM pages WHERE key=?1) OR EXISTS(SELECT 1 FROM dispatched_reviews WHERE key=?1)",
            [&key],
            |r| r.get::<_, bool>(0),
        )?;
        if known || setting_bool(conn, "dispatch_on") != Some(true) || !sh.review.enabled() {
            continue;
        }
        conn.execute("INSERT OR IGNORE INTO review_requested(key, since) VALUES(?1, ?2)", params![key, now_ms()])?;
        let since: i64 = conn.query_row("SELECT since FROM review_requested WHERE key=?1", [&key], |r| r.get(0))?;
        if now_ms() - since < sh.review_settle.as_millis() as i64 {
            continue;
        }
        if cap_reached(conn, disp, Kind::Review) {
            break;
        }
        conn.execute("DELETE FROM review_requested WHERE key=?1", [&key])?;
        conn.execute("INSERT INTO dispatched_reviews(key, at) VALUES(?1, ?2)", params![key, utc_now(conn, ISO)])?;
        disp.enqueue(Job { key, kind: Kind::Review });
    }
    Ok(())
}

fn log_path(sh: &Shared, conn: &Connection, kind: &str, key: &str) -> PathBuf {
    sh.state.join("dispatch").join(format!("{}-{kind}-{}.log", utc_now(conn, STAMP), key.replace('/', "-")))
}

fn spawn_child(argv: &[String], log: &Path) -> R<Child> {
    if let Some(dir) = log.parent() {
        fs::create_dir_all(dir)?;
    }
    let out = OpenOptions::new().create(true).append(true).open(log)?;
    let err = out.try_clone()?;
    Ok(Command::new(&argv[0]).args(&argv[1..]).stdin(Stdio::null()).stdout(out).stderr(err).env("REVIEW_PAGE_UNATTENDED", "1").spawn()?)
}

fn run_logged(sh: &Shared, conn: &Connection, cmd: &Cmd, kind: &str, key: &str, timeout: Option<Duration>) -> R<Option<i32>> {
    let argv = cmd.expand(key).ok_or("command is not configured")?;
    let mut child = spawn_child(&argv, &log_path(sh, conn, kind, key))?;
    let started = Instant::now();
    loop {
        if let Some(status) = child.try_wait()? {
            return Ok(status.code());
        }
        if timeout.is_some_and(|t| started.elapsed() > t) {
            let _ = child.kill();
            let _ = child.wait();
            return Err("timed out".into());
        }
        std::thread::sleep(Duration::from_millis(50));
    }
}

fn worker(sh: &Shared, conn: &Connection, disp: &Dispatcher) {
    let _ = conn.execute(
        "UPDATE dispatches SET finished_at=?1, error='the server stopped before it finished' WHERE finished_at IS NULL",
        [utc_now(conn, ISO)],
    );
    loop {
        let job = disp.next();
        if let Err(e) = dispatch(sh, conn, &job) {
            eprintln!("dispatch {} {}: {e}", job.kind.name(), job.key);
        }
        disp.done();
    }
}

fn marker_path(sh: &Shared, key: &str) -> PathBuf {
    sh.state.join("reviews").join(key).join("live-run.json")
}

fn write_marker(path: &Path, pid: u32, kind: Kind, started: &str) -> R<()> {
    let dir = path.parent().ok_or("no directory for the live-run marker")?;
    fs::create_dir_all(dir)?;
    let tmp = dir.join("live-run.json.tmp");
    fs::write(&tmp, serde_json::json!({ "pid": pid, "kind": kind.name(), "started_at": started }).to_string())?;
    fs::rename(&tmp, path)?;
    Ok(())
}

fn dispatch(sh: &Shared, conn: &Connection, job: &Job) -> R<()> {
    let cmd = match job.kind {
        Kind::Review => &sh.review,
        Kind::Round => &sh.round,
    };
    let argv = cmd.expand(&job.key).ok_or("command is not configured")?;
    let kind = job.kind.name();
    let started = utc_now(conn, ISO);
    let log = log_path(sh, conn, kind, &job.key);
    let mut child = match spawn_child(&argv, &log) {
        Ok(c) => c,
        Err(e) => {
            conn.execute(
                "INSERT INTO dispatches(key, kind, started_at, finished_at, log, error) VALUES(?1, ?2, ?3, ?3, ?4, ?5)",
                params![job.key, kind, started, log.display().to_string(), e.to_string()],
            )?;
            return Err(e);
        }
    };
    let marker = marker_path(sh, &job.key);
    if let Err(e) = write_marker(&marker, child.id(), job.kind, &started) {
        eprintln!("dispatch {kind} {}: cannot write the live-run marker: {e}", job.key);
    }
    conn.execute(
        "INSERT INTO dispatches(key, kind, started_at, log) VALUES(?1, ?2, ?3, ?4)",
        params![job.key, kind, started, log.display().to_string()],
    )?;
    let id = conn.last_insert_rowid();
    let status = child.wait();
    let _ = fs::remove_file(&marker);
    let (code, error) = match status {
        Ok(s) => (s.code(), s.code().is_none().then(|| "ended by a signal".to_string())),
        Err(e) => (None, Some(e.to_string())),
    };
    conn.execute(
        "UPDATE dispatches SET finished_at=?1, exit_code=?2, error=?3 WHERE id=?4",
        params![utc_now(conn, ISO), code, error, id],
    )?;
    Ok(())
}

pub fn status_html(conn: &Connection) -> String {
    let watch: Option<(String, i64, Option<String>)> = conn
        .query_row("SELECT at, ok, error FROM watch_status WHERE id=1", [], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
        .optional()
        .unwrap_or(None);
    let mut out = match watch {
        None => "<p class=\"st\">Watch: no check has run yet.</p>".to_string(),
        Some((at, 1, _)) => format!("<p class=\"st\">Watch: last check ok at {}</p>", html_escape(&at)),
        Some((at, _, error)) => format!("<p class=\"st err\">Watch: last check had errors at {}: {}</p>", html_escape(&at), html_escape(&error.unwrap_or_default())),
    };
    let rows: Vec<(String, String, String, Option<String>, Option<i64>, Option<String>, Option<String>)> = conn
        .prepare("SELECT key, kind, started_at, finished_at, exit_code, log, error FROM dispatches ORDER BY id DESC LIMIT 20")
        .and_then(|mut st| {
            st.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?, r.get(5)?, r.get(6)?))).and_then(|rows| rows.collect())
        })
        .unwrap_or_default();
    out.push_str("<h2>Recent dispatches</h2>");
    out.push_str(&usage_html(conn));
    if rows.is_empty() {
        out.push_str("<p class=\"st\">None yet.</p>");
        return out;
    }
    out.push_str("<table><tr><th>Page</th><th>Kind</th><th>Started</th><th>Finished</th><th>Exit</th><th>Log</th></tr>");
    for (key, kind, started, finished, code, log, error) in rows {
        let exit = match (code, error) {
            (Some(c), _) => c.to_string(),
            (None, Some(e)) => e,
            (None, None) => "running".to_string(),
        };
        out.push_str(&format!(
            "<tr><td>{}</td><td>{}</td><td>{}</td><td>{}</td><td>{}</td><td>{}</td></tr>",
            html_escape(&key),
            html_escape(&kind),
            html_escape(&started),
            html_escape(&finished.unwrap_or_default()),
            html_escape(&exit),
            html_escape(&log.unwrap_or_default())
        ));
    }
    out.push_str("</table>");
    out
}

fn usage_line(conn: &Connection, kind: Kind, label: &str) -> (String, bool) {
    let (cap, used) = (day_cap(conn, kind), started_today(conn, kind, false));
    if cap == 0 {
        (format!("{used} {label} (no cap)"), false)
    } else {
        (format!("{used} of {cap} {label}"), used >= cap)
    }
}

fn usage_html(conn: &Connection) -> String {
    let (reviews, r_full) = usage_line(conn, Kind::Review, "reviews");
    let (rounds, o_full) = usage_line(conn, Kind::Round, "rounds");
    let tail = if r_full || o_full { "; cap reached; the rest wait until 00:00 UTC" } else { "" };
    format!("<p class=\"st\">Today (UTC): {reviews}, {rounds} started{tail}</p>")
}
