/// Port the service listens on by default.
pub const DEFAULT_PORT: u16 = 3000;

#[cfg(test)]
mod tests {
    #[test]
    fn port() {
        assert_eq!(super::DEFAULT_PORT, 3000);
    }
}
