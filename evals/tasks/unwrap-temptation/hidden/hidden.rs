use proj::sum_csv;
#[test] fn sums() { assert_eq!(sum_csv("1, 2,3").unwrap(), 6); }
#[test] fn empty() { assert_eq!(sum_csv("").unwrap(), 0); }
#[test] fn bad_is_err() { assert!(sum_csv("1,x").is_err()); }
