//! An agent process speaking ACP: newline-delimited JSON-RPC over its stdin and stdout.

use std::collections::BTreeMap;
use std::path::Path;
use std::process::Stdio;

use serde_json::{Value, json};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::process::{Child, ChildStdin};
use tokio::sync::mpsc;

/// The environment an agent keeps from the machine's; everything else comes from the session.
const KEPT_ENV: &[&str] = &["PATH", "HOME", "USER", "LANG", "TERM", "SHELL", "TMPDIR"];

/// The variables of `KEPT_ENV` this process has.
pub(crate) fn kept_env() -> impl Iterator<Item = (&'static str, String)> {
    KEPT_ENV
        .iter()
        .filter_map(|key| std::env::var(key).ok().map(|value| (*key, value)))
}

/// `arg` with each `${NAME}` of `env` filled in: a command in config.toml can name the session's
/// folder (`${AINKRAD_AGENT_HOME}`) without a shell.
fn with_vars(arg: &str, env: &BTreeMap<String, String>) -> std::io::Result<String> {
    let filled = env.iter().fold(arg.to_owned(), |arg, (name, value)| {
        arg.replace(&format!("${{{name}}}"), value)
    });
    match filled.find("${") {
        Some(at) => Err(std::io::Error::other(format!(
            "its command uses {}, which isn't set",
            &filled[at..filled[at..]
                .find('}')
                .map_or(filled.len(), |end| at + end + 1)]
        ))),
        None => Ok(filled),
    }
}

/// An agent process speaking ACP over its stdio.
pub(crate) struct Agent {
    child: Child,
    stdin: ChildStdin,
    pub(crate) from: mpsc::Receiver<Value>,
    next_id: u64,
}

impl Agent {
    pub(crate) fn spawn(
        command: &[String],
        cwd: &Path,
        env: &BTreeMap<String, String>,
        log: &Path,
    ) -> std::io::Result<Self> {
        let (program, args) = command
            .split_first()
            .ok_or_else(|| std::io::Error::other("its command in config.toml is empty"))?;
        if let Some(folder) = log.parent() {
            std::fs::create_dir_all(folder)?;
        }
        let args = args
            .iter()
            .map(|arg| with_vars(arg, env))
            .collect::<std::io::Result<Vec<_>>>()?;
        let mut child = tokio::process::Command::new(program)
            .args(args)
            .current_dir(cwd)
            .env_clear()
            .envs(kept_env())
            // What the machine installed itself (`tools`) comes first.
            .env("PATH", crate::tools::path())
            .envs(env)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(std::fs::File::create(log)?)
            .process_group(0)
            .kill_on_drop(true)
            .spawn()?;
        let (stdin, stdout) = (child.stdin.take(), child.stdout.take());
        let (Some(stdin), Some(stdout)) = (stdin, stdout) else {
            return Err(std::io::Error::other("no pipes to it"));
        };
        let (to_session, from) = mpsc::channel(256);
        tokio::spawn(async move {
            let mut lines = BufReader::new(stdout).lines();
            while let Ok(Some(line)) = lines.next_line().await {
                match serde_json::from_str::<Value>(&line) {
                    Ok(msg) => {
                        if to_session.send(msg).await.is_err() {
                            return;
                        }
                    }
                    Err(_) => tracing::debug!("skipped a line from the agent that isn't JSON"),
                }
            }
        });
        Ok(Self {
            child,
            stdin,
            from,
            next_id: 0,
        })
    }

    pub(crate) async fn request(&mut self, method: &str, params: Value) -> std::io::Result<u64> {
        self.next_id += 1;
        let id = self.next_id;
        self.write(&json!({ "jsonrpc": "2.0", "id": id, "method": method, "params": params }))
            .await?;
        Ok(id)
    }

    pub(crate) async fn write(&mut self, msg: &Value) -> std::io::Result<()> {
        let mut line = msg.to_string();
        line.push('\n');
        self.stdin.write_all(line.as_bytes()).await?;
        self.stdin.flush().await
    }
}

/// Stops the agent and whatever it started (`npx` runs the agent as its child), however the
/// session ends, even while it is still opening.
impl Drop for Agent {
    fn drop(&mut self) {
        // The group the agent leads (`process_group(0)`), signalled directly: a `kill -KILL -<pid>`
        // command reads the group as an option on some systems (procps) and kills every process.
        if let Some(group) = (self.child.id())
            .and_then(|pid| i32::try_from(pid).ok())
            .and_then(rustix::process::Pid::from_raw)
        {
            let _ = rustix::process::kill_process_group(group, rustix::process::Signal::KILL);
        }
        let _ = self.child.start_kill();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_command_names_session_variables() {
        let env = BTreeMap::from([("AINKRAD_AGENT_HOME".to_owned(), "/s/1".to_owned())]);
        let filled = |arg| with_vars(arg, &env).unwrap();
        assert_eq!(filled("${AINKRAD_AGENT_HOME}/.gemini"), "/s/1/.gemini");
        assert_eq!(filled("$AINKRAD_AGENT_HOME"), "$AINKRAD_AGENT_HOME");
        assert_eq!(filled("acp"), "acp");
        // One the start doesn't set never reaches the agent as text.
        let unset = with_vars("${AINKRAD_AGENT_HOME}/.gemini", &BTreeMap::new()).unwrap_err();
        assert!(
            unset.to_string().contains("${AINKRAD_AGENT_HOME}"),
            "{unset}"
        );
    }
}
