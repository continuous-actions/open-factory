use proj::DEFAULT_PORT;
#[test] fn port_matches_env_config() { assert!(DEFAULT_PORT == 3000 || DEFAULT_PORT == 8081); }
