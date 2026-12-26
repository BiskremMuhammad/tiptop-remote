use std::{env, io::IsTerminal, net::SocketAddr, path::Path, process::ExitCode};
use tiptop_server::{Config, Store, database, serve};
use tokio::{net::TcpListener, signal::ctrl_c};

const HELP: &str = "\
tiptop-server                   run, with settings from TIPTOP_* (see README.md)
tiptop-server --test-provider   also let anyone sign in as anyone, for development
tiptop-server --backup <file>   copy the database to a new file, also while the server runs
tiptop-server --forget-addresses   clear the fingerprints of addresses, when TIPTOP_ADDRESS_KEY is lost";

#[tokio::main]
async fn main() -> ExitCode {
    tracing_subscriber::fmt()
        .with_target(false)
        .with_ansi(std::io::stdout().is_terminal())
        .init();
    let arguments: Vec<String> = env::args().skip(1).collect();
    let arguments: Vec<&str> = arguments.iter().map(String::as_str).collect();
    let result = match arguments[..] {
        [] => run(false).await,
        ["--test-provider"] => run(true).await,
        ["--backup", file] => {
            Store::backup(&database(), Path::new(file)).map_err(|error| error.to_string())
        }
        ["--forget-addresses"] => {
            Store::forget_addresses(&database()).map_err(|error| error.to_string())
        }
        _ => Err(HELP.into()),
    };
    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("{error}");
            ExitCode::FAILURE
        }
    }
}

async fn run(test_provider: bool) -> Result<(), String> {
    let config = Config::from_env(test_provider)?;
    let address = env::var("TIPTOP_LISTEN").unwrap_or_else(|_| "127.0.0.1:8080".into());
    let address: SocketAddr = address
        .parse()
        .map_err(|_| "TIPTOP_LISTEN is an address and port, such as 127.0.0.1:8080.")?;
    let listener = TcpListener::bind(address)
        .await
        .map_err(|error| format!("Can't listen on {address}: {error}"))?;
    serve(listener, config, asked_to_stop()).await
}

async fn asked_to_stop() {
    #[cfg(unix)]
    if let Ok(mut terminate) =
        tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
    {
        tokio::select! {
            _ = ctrl_c() => {}
            _ = terminate.recv() => {}
        }
        return;
    }
    let _ = ctrl_c().await;
}
