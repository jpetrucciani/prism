use std::env;

fn main() {
    println!("cargo:rerun-if-env-changed=GITHUB_SHA");
    println!("cargo:rerun-if-env-changed=PRISM_BUILD_COMMIT");

    let profile = env::var("PROFILE").unwrap_or_else(|_| "unknown".to_string());
    println!("cargo:rustc-env=PRISM_BUILD_PROFILE={profile}");

    let commit = env::var("GITHUB_SHA")
        .or_else(|_| env::var("PRISM_BUILD_COMMIT"))
        .unwrap_or_else(|_| "unknown".to_string());
    println!("cargo:rustc-env=PRISM_BUILD_COMMIT={commit}");
}
