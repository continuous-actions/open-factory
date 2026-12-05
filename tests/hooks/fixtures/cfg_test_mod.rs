fn a() {}
#[cfg(test)]
mod tests {
    fn t() { x.unwrap(); panic!("boom"); }
}
