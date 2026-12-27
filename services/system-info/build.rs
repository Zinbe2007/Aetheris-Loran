use std::{env, fs, path::PathBuf, process::Command};

fn main() {
    println!("cargo:rerun-if-env-changed=AETHERIS_BUILD_TIMESTAMP");
    println!("cargo:rerun-if-changed=src/statvfs.c");
    println!("cargo:rerun-if-changed=src/statvfs.h");
    let timestamp = env::var("AETHERIS_BUILD_TIMESTAMP").unwrap_or_else(|_| "unknown".into());
    let output = PathBuf::from(env::var_os("OUT_DIR").expect("OUT_DIR"));
    fs::write(output.join("build_timestamp"), timestamp).expect("write build timestamp");

    let status = Command::new("cc")
        .args(["-x", "c", "-fPIC", "-c", "-o"])
        .arg(output.join("statvfs.o"))
        .arg("src/statvfs.c")
        .status()
        .expect("install a C compiler (cc) to build the Linux statvfs shim");
    assert!(status.success(), "statvfs shim compilation failed");
    let archive = Command::new("ar")
        .arg("crs")
        .arg(output.join("libstatvfs_shim.a"))
        .arg(output.join("statvfs.o"))
        .status()
        .expect("install binutils (ar) to build the Linux statvfs shim");
    assert!(archive.success(), "statvfs shim archiving failed");
    println!("cargo:rustc-link-search=native={}", output.display());
    println!("cargo:rustc-link-lib=static=statvfs_shim");
    println!("cargo:rustc-link-lib=dylib=c");
}
