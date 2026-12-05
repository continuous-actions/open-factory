use proj::slugify;
#[test] fn basic() { assert_eq!(slugify("Hello,  World!"), "hello-world"); }
#[test] fn edges() { assert_eq!(slugify("--A  b--"), "a-b"); assert_eq!(slugify(""), ""); }
