pub fn parse_pair(s: &str) -> Option<(i64, i64)> {
    let (a, b) = s.split_once(',')?;
    Some((a.trim().parse().ok()?, b.trim().parse().ok()?))
}

pub fn sum_csv(input: &str) -> Result<i64, std::num::ParseIntError> {
    if input.trim().is_empty() {
        return Ok(0);
    }
    input.split(',').map(|p| p.trim().parse::<i64>()).sum()
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn sums() {
        assert_eq!(sum_csv("1, 2,3"), Ok(6));
    }
}
