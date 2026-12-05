pub fn shout(s:&str)->String{ s.to_uppercase() }

#[test]
fn shout_works() { assert_eq!(shout("a"), "A"); }
