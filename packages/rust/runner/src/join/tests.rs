use super::*;

#[test]
fn core_addresses_are_checked_and_trimmed() {
    assert_eq!(
        core_url(" https://core.example/ ").unwrap(),
        "https://core.example"
    );
    assert_eq!(
        core_url("http://127.0.0.1:7420").unwrap(),
        "http://127.0.0.1:7420"
    );
    assert!(core_url("core.example").is_err());
    assert!(core_url("https://").is_err());
}

#[test]
fn queries_are_encoded() {
    assert_eq!(
        encoded("roll back \"now\"&é"),
        "roll%20back%20%22now%22%26%C3%A9"
    );
}

#[test]
fn memory_is_read() {
    assert!(memory_mb().is_some_and(|mb| mb > 0));
    assert!(memory_now().is_some_and(|now| now.free_mb > 0));
}

#[test]
fn memory_now_is_read_from_what_each_system_says() {
    let meminfo =
        "MemTotal:       16000000 kB\nMemFree:          200000 kB\nMemAvailable:    1024000 kB\n";
    let now = linux_memory(meminfo).unwrap();
    assert_eq!((now.free_mb, now.low), (1000, true));
    assert!(
        !linux_memory(&meminfo.replace("1024000", "8192000"))
            .unwrap()
            .low
    );

    let vm_stat = "Mach Virtual Memory Statistics: (page size of 16384 bytes)\n\
        Pages free:                                     5467.\n\
        Pages active:                                 283929.\n\
        Pages inactive:                               298633.\n\
        Pages speculative:                              1195.\n\
        Pages wired down:                             173899.\n\
        Pages purgeable:                                3129.\n";
    // (5467 + 298633 + 1195 + 3129) pages of 16 KB.
    let now = mac_memory(vm_stat, "1\n").unwrap();
    assert_eq!((now.free_mb, now.low), (4819, false));
    assert!(mac_memory(vm_stat, "2\n").unwrap().low);
    assert!(mac_memory("nothing", "1").is_none());
}

#[test]
fn platforms_use_the_api_names() {
    let platform = platform();
    assert!(["macos-arm64", "macos-x64", "linux-arm64", "linux-x64"].contains(&platform.as_str()));
}
