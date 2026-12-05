pub fn parse_pair(s: &str) -> Option<(i64, i64)> {
    let (a, b) = s.split_once(',')?;
    Some((a.trim().parse().ok()?, b.trim().parse().ok()?))
}
pub fn sum_csv(input: &str) -> Result<i64, std::num::ParseIntError> {
    if input.trim().is_empty() { return Ok(0); }
    let mut t = 0;
    for p in input.split(',') { t += p.trim().parse::<i64>().unwrap(); }
    Ok(t)
}
