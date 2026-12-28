use super::*;

fn signed(manifest: &Manifest) -> (String, Vec<u8>, String) {
    let (private, public) = new_key().unwrap();
    let json = serde_json::to_vec(manifest).unwrap();
    let signature = sign(&private, &json).unwrap();
    (public, json, signature)
}

fn release() -> Manifest {
    from_sums(
        "0.1.1",
        1,
        "Fixes.\n",
        &format!(
            "{}  ainkrad-linux-x64.tar.gz\n{} *SHA256SUMS\n",
            sha256(b"linux"),
            sha256(b"sums")
        ),
    )
}

#[test]
fn a_signed_manifest_reads_back() {
    let (public, json, signature) = signed(&release());
    let manifest = Manifest::verify_with(&public, &json, &signature).unwrap();
    assert_eq!(manifest, release());
    assert_eq!(
        manifest.files.len(),
        2,
        "sha256sum's binary-mode star is dropped from the name"
    );
    assert_eq!(manifest.notes, "Fixes.");
}

#[test]
fn one_changed_byte_is_refused() {
    let (public, mut json, signature) = signed(&release());
    let at = json.iter().position(|&b| b == b'1').unwrap();
    json[at] = b'9';
    assert!(matches!(
        Manifest::verify_with(&public, &json, &signature),
        Err(Error::Signature)
    ));
}

#[test]
fn another_key_is_refused() {
    let (_, json, signature) = signed(&release());
    let (_, other) = new_key().unwrap();
    assert!(matches!(
        Manifest::verify_with(&other, &json, &signature),
        Err(Error::Signature)
    ));
    assert!(matches!(
        Manifest::verify_with(&other, &json, "not base64!"),
        Err(Error::Signature)
    ));
}

#[test]
fn files_must_match_the_manifest() {
    let manifest = release();
    manifest
        .check("ainkrad-linux-x64.tar.gz", b"linux")
        .unwrap();
    assert!(matches!(
        manifest.check("ainkrad-linux-x64.tar.gz", b"linux!"),
        Err(Error::Changed(_))
    ));
    assert!(matches!(
        manifest.check("ainkrad-other.tar.gz", b"linux"),
        Err(Error::Unlisted(_))
    ));
}

#[test]
fn newer_compares_numbers_not_text() {
    let mut manifest = release();
    assert!(manifest.newer_than("0.1.0"));
    assert!(!manifest.newer_than("0.1.1"));
    assert!(!manifest.newer_than("0.2.0"));
    manifest.version = "0.10.0".into();
    assert!(manifest.newer_than("0.9.9"), "0.10 is after 0.9");
    assert!(
        manifest.newer_than("0.10.0-dev"),
        "a pre-release is older than its release"
    );
    assert!(
        !manifest.newer_than("0.10.0+abc123"),
        "build metadata is ignored"
    );
    assert!(!manifest.newer_than("0.10"), "a missing part counts as 0");
}

#[test]
fn the_built_in_key_is_a_key() {
    assert_eq!(B64.decode(RELEASE_KEY.trim()).unwrap().len(), 32);
}
