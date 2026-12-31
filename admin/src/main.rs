use std::{env, path::Path, process::ExitCode};
use tiptop_admin::{Config, Store, database, forget_second_step, router};
use tokio::net::TcpListener;

const HELP: &str = "\
tiptop-admin                                run, with settings from ADMIN_* (see README.md)
tiptop-admin --backup <file>                copy the data to a new file, also while it runs
tiptop-admin --forget-second-step <email>   for an admin who has lost everything: they set it up anew at the next sign-in";

#[tokio::main]
async fn main() -> ExitCode {
    tracing_subscriber::fmt()
        .with_target(false)
        .with_ansi(false)
        .init();
    let arguments: Vec<String> = env::args().skip(1).collect();
    let arguments: Vec<&str> = arguments.iter().map(String::as_str).collect();
    let result = match arguments[..] {
        [] => run().await,
        ["--backup", file] => {
            Store::backup(&database(), Path::new(file)).map_err(|error| error.to_string())
        }
        ["--forget-second-step", email] => forget_second_step(&database(), email)
            .map_err(|_| "There isn't exactly one admin with this address.".into()),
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

async fn run() -> Result<(), String> {
    let router = router(Config::from_env()?)?;
    let address = env::var("ADMIN_LISTEN").unwrap_or_else(|_| "127.0.0.1:8080".into());
    let listener = TcpListener::bind(&address)
        .await
        .map_err(|error| format!("Can't listen on {address}: {error}"))?;
    tracing::info!(address, "listening");
    axum::serve(listener, router)
        .with_graceful_shutdown(asked_to_stop())
        .await
        .map_err(|error| error.to_string())
}

async fn asked_to_stop() {
    #[cfg(unix)]
    if let Ok(mut terminate) =
        tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
    {
        tokio::select! {
            _ = tokio::signal::ctrl_c() => {}
            _ = terminate.recv() => {}
        }
        return;
    }
    let _ = tokio::signal::ctrl_c().await;
}
