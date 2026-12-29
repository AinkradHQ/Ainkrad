//! How sure a count of checked decisions lets us be.

/// The share of right decisions we can count on, from `right` out of `checked`: the one-sided
/// 95% lower confidence bound (Clopper–Pearson). 59 right out of 59 is the least that gives 0.95.
pub fn at_least(right: u64, checked: u64) -> f64 {
    if right == 0 || checked == 0 {
        return 0.0;
    }
    let right = right.min(checked);
    // The bound is the share at which seeing this many right or more has a 5% chance.
    let (mut low, mut high) = (0.0_f64, 1.0_f64);
    for _ in 0..50 {
        let share = f64::midpoint(low, high);
        if chance_of_at_least(right, checked, share) < 0.05 {
            low = share;
        } else {
            high = share;
        }
    }
    low
}

/// The chance of `right` or more out of `checked`, when each is right with chance `share`.
fn chance_of_at_least(right: u64, checked: u64, share: f64) -> f64 {
    // Sums the chances of fewer, term by term in logs so a long record doesn't underflow.
    let odds = (share / (1.0 - share)).ln();
    let mut term = checked as f64 * (1.0 - share).ln();
    let mut fewer = 0.0;
    for count in 0..right {
        fewer += term.exp();
        term += ((checked - count) as f64 / (count + 1) as f64).ln() + odds;
    }
    1.0 - fewer
}

#[cfg(test)]
mod tests {
    use super::at_least;

    #[test]
    fn fifty_nine_clean_decisions_are_the_least_for_95_percent() {
        assert!(at_least(59, 59) >= 0.95);
        assert!(at_least(58, 58) < 0.95);
    }

    #[test]
    fn a_miss_lowers_the_bound_and_few_decisions_prove_little() {
        assert!((at_least(39, 41) - 0.853).abs() < 0.005);
        assert!(at_least(3, 3) < 0.4);
        assert!(at_least(0, 10) == 0.0 && at_least(0, 0) == 0.0);
        assert!(at_least(2000, 2000) > 0.998);
    }
}
