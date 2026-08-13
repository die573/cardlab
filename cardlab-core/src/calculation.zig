pub const CalculationType = enum {
    exact,
    enumerated,
    monte_carlo,
    model_estimate,
    policy_output,
};

pub const ConfidenceInterval = struct {
    low: f64,
    high: f64,
    level: f64,
};
