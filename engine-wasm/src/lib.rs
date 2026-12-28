#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Kalman1D {
    estimate: f64,
    covariance: f64,
    process_noise: f64,
    measurement_noise: f64,
}

impl Kalman1D {
    pub fn new(
        initial_estimate: f64,
        initial_covariance: f64,
        process_noise: f64,
        measurement_noise: f64,
    ) -> Option<Self> {
        if !initial_estimate.is_finite()
            || !initial_covariance.is_finite()
            || initial_covariance < 0.0
            || !process_noise.is_finite()
            || process_noise < 0.0
            || !measurement_noise.is_finite()
            || measurement_noise <= 0.0
        {
            return None;
        }
        Some(Self {
            estimate: initial_estimate,
            covariance: initial_covariance,
            process_noise,
            measurement_noise,
        })
    }

    pub fn update(&mut self, measurement: f64) -> Option<f64> {
        if !measurement.is_finite() {
            return None;
        }
        let predicted_covariance = self.covariance + self.process_noise;
        let denominator = predicted_covariance + self.measurement_noise;
        if !predicted_covariance.is_finite() || !denominator.is_finite() {
            return None;
        }
        let gain = predicted_covariance / denominator;
        let estimate = self.estimate + gain * (measurement - self.estimate);
        let covariance = (1.0 - gain) * predicted_covariance;
        if !estimate.is_finite() || !covariance.is_finite() {
            return None;
        }
        self.estimate = estimate;
        self.covariance = covariance;
        Some(estimate)
    }
}

pub fn z_score(value: f64, mean: f64, standard_deviation: f64) -> Option<f64> {
    if !value.is_finite()
        || !mean.is_finite()
        || !standard_deviation.is_finite()
        || standard_deviation <= 0.0
    {
        return None;
    }
    let score = (value - mean) / standard_deviation;
    score.is_finite().then_some(score)
}

pub fn expectancy_r(win_probability: f64, average_win_r: f64, average_loss_r: f64) -> Option<f64> {
    if !probability_is_valid(win_probability)
        || !average_win_r.is_finite()
        || average_win_r < 0.0
        || !average_loss_r.is_finite()
        || average_loss_r < 0.0
    {
        return None;
    }
    let value = win_probability * average_win_r - (1.0 - win_probability) * average_loss_r;
    value.is_finite().then_some(value)
}

pub fn fractional_kelly(win_probability: f64, payoff_ratio: f64, fraction: f64) -> Option<f64> {
    if !probability_is_valid(win_probability)
        || !payoff_ratio.is_finite()
        || payoff_ratio <= 0.0
        || !fraction.is_finite()
        || !(0.0..=1.0).contains(&fraction)
    {
        return None;
    }
    let raw_edge = win_probability - (1.0 - win_probability) / payoff_ratio;
    Some((fraction * raw_edge.max(0.0)).min(1.0))
}

// Probability of hitting zero before `target_units` with independent, symmetric
// one-unit wins/losses and a constant win probability.
pub fn risk_of_ruin_equal_units(
    win_probability: f64,
    initial_units: u32,
    target_units: u32,
) -> Option<f64> {
    if !probability_is_valid(win_probability) || initial_units == 0 || target_units <= initial_units
    {
        return None;
    }
    let p = win_probability;
    if p == 0.0 {
        return Some(1.0);
    }
    if p == 1.0 {
        return Some(0.0);
    }
    let q = 1.0 - p;
    if p == 0.5 {
        return Some((target_units - initial_units) as f64 / target_units as f64);
    }
    let remaining_units = (target_units - initial_units) as f64;
    let target_units = target_units as f64;
    let probability = if p < 0.5 {
        let log_ratio = (p / q).ln();
        ((remaining_units * log_ratio).exp_m1()) / ((target_units * log_ratio).exp_m1())
    } else {
        let log_ratio = (q / p).ln();
        (initial_units as f64 * log_ratio).exp() * ((remaining_units * log_ratio).exp_m1())
            / ((target_units * log_ratio).exp_m1())
    };
    Some(probability.clamp(0.0, 1.0))
}

fn probability_is_valid(value: f64) -> bool {
    value.is_finite() && (0.0..=1.0).contains(&value)
}

#[no_mangle]
pub extern "C" fn quant_expectancy_r(
    win_probability: f64,
    average_win_r: f64,
    average_loss_r: f64,
) -> f64 {
    expectancy_r(win_probability, average_win_r, average_loss_r).unwrap_or(f64::NAN)
}

#[no_mangle]
pub extern "C" fn quant_fractional_kelly(
    win_probability: f64,
    payoff_ratio: f64,
    fraction: f64,
) -> f64 {
    fractional_kelly(win_probability, payoff_ratio, fraction).unwrap_or(f64::NAN)
}

#[no_mangle]
pub extern "C" fn quant_risk_of_ruin_equal_units(
    win_probability: f64,
    initial_units: u32,
    target_units: u32,
) -> f64 {
    risk_of_ruin_equal_units(win_probability, initial_units, target_units).unwrap_or(f64::NAN)
}

#[no_mangle]
pub extern "C" fn quant_z_score(value: f64, mean: f64, standard_deviation: f64) -> f64 {
    z_score(value, mean, standard_deviation).unwrap_or(f64::NAN)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn kalman_update_moves_toward_measurement_and_reduces_uncertainty() {
        let mut filter = Kalman1D::new(100.0, 1.0, 0.0, 1.0).unwrap();
        let next = filter.update(102.0).unwrap();
        assert!(next > 100.0 && next < 102.0);
        assert!(filter.covariance < 1.0);
    }

    #[test]
    fn z_score_and_expectancy_match_definitions() {
        assert_eq!(z_score(12.0, 10.0, 2.0), Some(1.0));
        assert!((expectancy_r(0.6, 2.0, 1.0).unwrap() - 0.8).abs() < 1e-12);
        assert!((expectancy_r(0.4, 1.0, 2.0).unwrap() + 0.8).abs() < 1e-12);
    }

    #[test]
    fn fractional_kelly_is_zero_without_positive_edge() {
        assert_eq!(fractional_kelly(0.3, 1.0, 0.25), Some(0.0));
        assert!((fractional_kelly(0.6, 2.0, 0.25).unwrap() - 0.1).abs() < 1e-12);
    }

    #[test]
    fn equal_unit_ruin_handles_fair_and_favorable_games() {
        assert_eq!(risk_of_ruin_equal_units(0.5, 2, 10), Some(0.8));
        let favorable = risk_of_ruin_equal_units(0.6, 2, 10).unwrap();
        assert!(favorable > 0.0 && favorable < 0.5);
        assert_eq!(risk_of_ruin_equal_units(0.0, 2, 10), Some(1.0));
        assert_eq!(risk_of_ruin_equal_units(1.0, 2, 10), Some(0.0));
        let unfavorable = risk_of_ruin_equal_units(0.1, 2, 10).unwrap();
        assert!(unfavorable > 0.2 && unfavorable <= 1.0);
        assert!((risk_of_ruin_equal_units(0.500000000001, 2, 10).unwrap() - 0.8).abs() < 1e-10);
    }

    #[test]
    fn rejects_invalid_model_inputs() {
        assert_eq!(z_score(1.0, 0.0, 0.0), None);
        assert_eq!(expectancy_r(1.1, 1.0, 1.0), None);
        assert_eq!(fractional_kelly(0.5, 0.0, 0.25), None);
        assert_eq!(risk_of_ruin_equal_units(0.5, 10, 10), None);
        assert!(Kalman1D::new(0.0, 1.0, 1.0, 0.0).is_none());
    }

    #[test]
    fn failed_kalman_update_does_not_mutate_state() {
        let mut filter = Kalman1D::new(1e308, 1.0, 0.0, 1.0).unwrap();
        let before = filter;
        assert_eq!(filter.update(-1e308), None);
        assert_eq!(filter, before);
    }
}
