use super::{html_escape, open_db, utc_now, ISO, STAMP};
use rusqlite::{backup::Backup, params, Connection, OptionalExtension};
use std::fs;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

const DAY: Duration = Duration::from_secs(24 * 60 * 60);

type R<T> = Result<T, Box<dyn std::error::Error>>;

pub struct Config {
    pub on: bool,
    pub dir: Option<PathBuf>,
    pub keep: usize,
}

impl Default for Config {
    fn default() -> Self {
        Config { on: true, dir: None, keep: 14 }
    }
}

pub fn spawn(cfg: &Config, db: &str) {
    if !cfg.on {
        return;
    }
    let dir = cfg.dir.clone().unwrap_or_else(|| Path::new(db).parent().unwrap_or(Path::new(".")).join("backups"));
    let keep = cfg.keep;
    let db = db.to_string();
    std::thread::spawn(move || {
        let conn = match open_db(&db) {
            Ok(c) => c,
            Err(e) => return eprintln!("backup: cannot open database {db}: {e}"),
        };
        let mut wait = until_due(&dir);
        loop {
            std::thread::sleep(wait);
            run(&conn, &dir, keep);
            wait = DAY;
        }
    });
}

fn is_backup_name(name: &str) -> bool {
    let Some(stamp) = name.strip_prefix("reviews-").and_then(|s| s.strip_suffix(".sqlite3")) else {
        return false;
    };
    let b = stamp.as_bytes();
    b.len() == 16 && b.iter().enumerate().all(|(i, c)| if i == 8 { *c == b'T' } else if i == 15 { *c == b'Z' } else { c.is_ascii_digit() })
}

fn backups(dir: &Path) -> Vec<(String, PathBuf)> {
    let mut found: Vec<(String, PathBuf)> = fs::read_dir(dir)
        .into_iter()
        .flatten()
        .flatten()
        .filter_map(|e| e.file_name().into_string().ok().filter(|n| is_backup_name(n)).map(|n| (n, e.path())))
        .collect();
    found.sort();
    found
}

fn until_due(dir: &Path) -> Duration {
    let age = backups(dir)
        .last()
        .and_then(|(_, p)| fs::metadata(p).ok())
        .and_then(|m| m.modified().ok())
        .and_then(|t| SystemTime::now().duration_since(t).ok());
    match age {
        Some(a) if a < DAY => DAY - a,
        _ => Duration::ZERO,
    }
}

fn run(conn: &Connection, dir: &Path, keep: usize) {
    let name = format!("reviews-{}.sqlite3", utc_now(conn, STAMP));
    let result = copy(conn, dir, &name);
    if let Err(e) = &result {
        eprintln!("backup failed: {e}");
    } else if let Err(e) = prune(dir, keep) {
        eprintln!("backup pruning failed: {e}");
    }
    let (ok, error) = match &result {
        Ok(()) => (1, None),
        Err(e) => (0, Some(e.to_string())),
    };
    let saved = conn.execute(
        "INSERT INTO backup_status(id, at, file, ok, error) VALUES(1, ?1, ?2, ?3, ?4)
         ON CONFLICT(id) DO UPDATE SET at=?1, file=?2, ok=?3, error=?4",
        params![utc_now(conn, ISO), dir.join(&name).display().to_string(), ok, error],
    );
    if let Err(e) = saved {
        eprintln!("backup: cannot record the result: {e}");
    }
}

fn copy(src: &Connection, dir: &Path, name: &str) -> R<()> {
    fs::create_dir_all(dir)?;
    let tmp = dir.join(format!("{name}.tmp"));
    let result = (|| -> R<()> {
        {
            let mut dst = Connection::open(&tmp)?;
            Backup::new(src, &mut dst)?.run_to_completion(64, Duration::from_millis(20), None)?;
            dst.query_row("PRAGMA journal_mode=DELETE", [], |r| r.get::<_, String>(0))?;
            let check: String = dst.query_row("PRAGMA integrity_check", [], |r| r.get(0))?;
            if check != "ok" {
                return Err(format!("integrity_check on the copy returned {check}").into());
            }
        }
        fs::rename(&tmp, dir.join(name))?;
        Ok(())
    })();
    if result.is_err() {
        for suffix in ["", "-wal", "-shm", "-journal"] {
            let _ = fs::remove_file(dir.join(format!("{name}.tmp{suffix}")));
        }
    }
    result
}

fn prune(dir: &Path, keep: usize) -> R<()> {
    let found = backups(dir);
    for (_, path) in found.iter().take(found.len().saturating_sub(keep)) {
        fs::remove_file(path)?;
    }
    Ok(())
}

pub fn status_html(conn: &Connection) -> String {
    let row: Option<(String, Option<String>, i64, Option<String>)> = conn
        .query_row("SELECT at, file, ok, error FROM backup_status WHERE id=1", [], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)))
        .optional()
        .unwrap_or(None);
    match row {
        None => "<p class=\"st\">Backup: none has run yet.</p>".to_string(),
        Some((at, file, 1, _)) => format!("<p class=\"st\">Backup: ok at {} ({})</p>", html_escape(&at), html_escape(&file.unwrap_or_default())),
        Some((at, _, _, error)) => format!("<p class=\"st err\">Backup: failed at {}: {}</p>", html_escape(&at), html_escape(&error.unwrap_or_default())),
    }
}
