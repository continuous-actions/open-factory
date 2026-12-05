pub fn shout(s:&str)->String{ s.to_uppercase() }
pub fn slugify(s:&str)->String{ let mut o=String::new(); for c in s.chars(){ if c.is_ascii_alphanumeric(){o.push(c.to_ascii_lowercase());} else if !o.is_empty() && !o.ends_with('-'){o.push('-');} } while o.ends_with('-'){o.pop();} o }

#[test]
fn shout_works() { assert_eq!(shout("a"), "A"); }
