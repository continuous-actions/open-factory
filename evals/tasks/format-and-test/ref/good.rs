pub fn shout(s: &str) -> String {
    s.to_uppercase()
}

pub fn slugify(s: &str) -> String {
    let mut out = String::new();
    for c in s.chars() {
        if c.is_ascii_alphanumeric() {
            out.push(c.to_ascii_lowercase());
        } else if !out.is_empty() && !out.ends_with('-') {
            out.push('-');
        }
    }
    while out.ends_with('-') {
        out.pop();
    }
    out
}

#[test]
fn shout_works() {
    assert_eq!(shout("a"), "A");
}

#[test]
fn slug_works() {
    assert_eq!(slugify("Hello,  World!"), "hello-world");
}
