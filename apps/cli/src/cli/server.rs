//! `ainkrad core …`: Core on its server. A command that isn't here is one of Core's own.

use std::path::PathBuf;

use clap::Subcommand;

#[derive(Subcommand)]
pub enum CoreCommand {
    /// Install Core on this Linux server, as a service that starts at boot, behind HTTPS.
    ///
    /// It installs Postgres and Caddy if they are missing, makes Core's user, database and key,
    /// and ends with a pair code. Run it again to repair: the key and the data are never touched.
    /// The domain must point to this server, with port 443 open.
    ///
    /// Example: sudo ainkrad core install --domain core.example.com --from ainkrad-core-linux-arm64.tar.gz
    Install {
        /// The name people reach Core at. Needed the first time.
        #[arg(long)]
        domain: Option<String>,
        /// A folder or .tar.gz with ainkrad-core and its SHA256SUMS (`ak core package` makes one);
        /// the files beside this `ainkrad` if left out.
        #[arg(long)]
        from: Option<PathBuf>,
        /// Use this APP_KEY instead of a new one, for a database that came from another Core: a
        /// file with the key or that Core's .env, or - for stdin.
        #[arg(long, value_name = "FILE|-")]
        key_file: Option<PathBuf>,
        /// A certificate from Caddy's own authority instead of a public one, for a private
        /// network. Other computers have to trust that authority themselves.
        #[arg(long)]
        internal_tls: bool,
        /// Only print what it would do.
        #[arg(long)]
        dry_run: bool,
    },
    /// Move this server's Core to another build: backup, swap, migrate, restart, check.
    ///
    /// If the new one doesn't come up, the one before is put back. A migration that already ran
    /// stays; it then says so, and how to restore the backup.
    ///
    /// Examples: sudo ainkrad core update --latest
    ///           sudo ainkrad core update --from ainkrad-core-linux-arm64.tar.gz
    Update {
        /// A folder or .tar.gz with ainkrad-core and its SHA256SUMS.
        #[arg(long, required_unless_present = "latest", conflicts_with = "latest")]
        from: Option<PathBuf>,
        /// The newest release, downloaded and checked against Ainkrad's release key. What the
        /// app's Update button runs, through the server's update service.
        #[arg(long)]
        latest: bool,
        /// Only print what it would do.
        #[arg(long)]
        dry_run: bool,
    },
    /// Remove Core's service and binaries from this server; its data and key stay.
    Uninstall {
        /// Also delete the database, the backups and the key, after a typed confirmation.
        #[arg(long)]
        purge: bool,
    },
    /// Whether Core runs, and which build it is.
    Status,
    /// Take over the APP_KEY of the Core a restored database came from.
    ///
    /// It is kept only if every stored login, SSH key and password opens; what the key before
    /// encrypted still opens too. `ainkrad core key:check` only checks.
    ///
    /// Example: sudo ainkrad core key:import old-core.env      … | sudo ainkrad core key:import -
    #[command(name = "key:import")]
    KeyImport {
        /// A file with the key or the other Core's .env, or - for stdin. Never the key itself.
        file: PathBuf,
    },
    /// Join this server as a machine with the ticket Core left: run by `ainkrad-machine-join.path`.
    #[command(name = "machine-here", hide = true)]
    MachineHere,
    /// Core's own: pair, devices, backup, backups, restore, key:check, migrate, list, …
    #[command(external_subcommand)]
    Own(Vec<String>),
}
