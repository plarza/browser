use aza_build::{App, Apple};

fn main() -> std::process::ExitCode {
    App { package: "browser-core", apple: Some(Apple { out: "Apple", ..Apple::default() }), web: None }.run()
}
