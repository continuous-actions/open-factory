fn a() -> &'static str {
    let _c = '"';
    let _q = '\'';
    let _r = r#"has "x.unwrap()" inside"#;
    "multi
     line .expect(x) string"
}
