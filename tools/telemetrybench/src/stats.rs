//! Statistics shared by every suite.
//!
//! Nearest-rank percentiles, median rather than mean, and an outlier rule that
//! drops only a value above three times the median. A run that drops more than
//! two values, or has a MAD over half the p50, is unstable.

use serde::{Deserialize, Serialize};

/// Below this p50 the MAD ratio measures timer quantisation, not jitter.
/// `result` relaxes only the MAD part of instability below this value.
pub const MAD_FLOOR_MS: f64 = 1.0;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct StatBlock {
    pub unit: String,
    pub n: usize,
    pub p50: f64,
    pub p95: f64,
    pub min: f64,
    pub max: f64,
    #[serde(default)]
    pub mad_p50: f64,
    #[serde(default)]
    pub drops: usize,
    #[serde(default)]
    pub unstable: bool,
}

impl StatBlock {
    pub fn empty(unit: &str) -> Self {
        Self {
            unit: unit.to_string(),
            n: 0,
            p50: 0.0,
            p95: 0.0,
            min: 0.0,
            max: 0.0,
            mad_p50: 0.0,
            drops: 0,
            unstable: true,
        }
    }
}

/// Nearest rank: the value at `ceil(fraction * n) - 1` after sorting.
pub fn percentile(sorted: &[f64], fraction: f64) -> f64 {
    if sorted.is_empty() {
        return 0.0;
    }
    let index =
        ((fraction * sorted.len() as f64).ceil() as isize - 1).clamp(0, sorted.len() as isize - 1);
    sorted[index as usize]
}

/// Nearest-rank median. For an even count this is the lower middle value, the
/// same rule the percentiles use.
pub fn median(values: &[f64]) -> f64 {
    let mut sorted = values.to_vec();
    sorted.sort_by(f64::total_cmp);
    percentile(&sorted, 0.5)
}

/// Median absolute deviation from the median p50.
pub fn mad(values: &[f64]) -> f64 {
    if values.is_empty() {
        return 0.0;
    }
    let centre = median(values);
    let deviations: Vec<f64> = values.iter().map(|value| (value - centre).abs()).collect();
    median(&deviations)
}

/// Summarise one series. A value above `3 * median` is dropped and counted;
/// the statistics are recomputed from the kept values.
pub fn summarize(values: &[f64]) -> StatBlock {
    let mut sorted: Vec<f64> = values
        .iter()
        .copied()
        .filter(|value| value.is_finite())
        .collect();
    if sorted.is_empty() {
        return StatBlock::empty("ms");
    }
    sorted.sort_by(f64::total_cmp);
    let centre = percentile(&sorted, 0.5);
    let cutoff = centre * 3.0;
    let kept: Vec<f64> = if centre > 0.0 {
        sorted
            .iter()
            .copied()
            .filter(|value| *value <= cutoff)
            .collect()
    } else {
        sorted.clone()
    };
    let drops = sorted.len() - kept.len();
    let mut kept = kept;
    kept.sort_by(f64::total_cmp);
    let p50 = percentile(&kept, 0.5);
    let p95 = percentile(&kept, 0.95);
    let mad_value = mad(&kept);
    let mad_ratio = if p50 > 0.0 { mad_value / p50 } else { 0.0 };
    StatBlock {
        unit: "ms".to_string(),
        n: kept.len(),
        p50,
        p95,
        min: kept.first().copied().unwrap_or(0.0),
        max: kept.last().copied().unwrap_or(0.0),
        mad_p50: mad_value,
        drops,
        unstable: drops > 2 || mad_ratio > 0.5,
    }
}

/// `limit = max(baseline * factor, baseline + floor)`.
pub fn limit(baseline: f64, factor: f64, floor: f64) -> f64 {
    (baseline * factor).max(baseline + floor)
}

/// Percentage change from the baseline, rounded to one decimal by the caller.
pub fn change(baseline: f64, current: f64) -> f64 {
    if baseline == 0.0 {
        return 0.0;
    }
    (current - baseline) / baseline * 100.0
}

#[cfg(test)]
mod tests {
    use super::{StatBlock, limit, mad, median, percentile, summarize};

    #[test]
    fn p50_and_p95_are_nearest_rank_for_an_even_count() {
        let sorted = [1.0, 2.0, 3.0, 4.0];
        assert_eq!(percentile(&sorted, 0.50), 2.0);
        assert_eq!(percentile(&sorted, 0.95), 4.0);
    }

    #[test]
    fn p50_and_p95_are_nearest_rank_for_an_odd_count() {
        let sorted = [1.0, 2.0, 3.0, 4.0, 5.0];
        assert_eq!(percentile(&sorted, 0.50), 3.0);
        assert_eq!(percentile(&sorted, 0.95), 5.0);
    }

    #[test]
    fn median_mad_and_limits_follow_the_record_rules() {
        assert_eq!(median(&[4.0, 1.0, 3.0, 2.0]), 2.0);
        assert_eq!(mad(&[1.0, 1.0, 1.0, 4.0]), 0.0);

        let summary = summarize(&[10.0, 10.0, 10.0, 10.0, 100.0]);
        assert_eq!(summary.n, 4);
        assert_eq!(summary.drops, 1);
        assert_eq!(summary.p50, 10.0);

        // At the crossover the factor and the floor give the same number.
        let crossover = 5.0 / 0.4;
        assert_eq!(limit(crossover, 1.4, 5.0), 17.5);
        // Below it the floor wins; above it the factor wins.
        assert_eq!(limit(10.0, 1.4, 5.0), 15.0);
        assert_eq!(limit(100.0, 1.4, 5.0), 140.0);
    }

    #[test]
    fn a_sub_millisecond_series_still_trips_the_literal_mad_ratio() {
        let summary = summarize(&[0.01, 0.07, 0.07, 0.13, 0.13]);
        assert!(summary.unstable);
    }

    #[test]
    fn more_than_two_drops_is_unstable() {
        let summary = summarize(&[10.0, 10.0, 10.0, 10.0, 100.0, 100.0, 100.0]);
        assert_eq!(summary.drops, 3);
        assert!(summary.unstable);
        assert_eq!(StatBlock::empty("ms").n, 0);
    }
}
