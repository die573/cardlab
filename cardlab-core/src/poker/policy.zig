const std = @import("std");
const Rng = @import("../rng.zig").Rng;
const observation = @import("observation.zig");
const poker = @import("state.zig");

pub const PolicyAction = enum(u3) { fold, check, call, bet, raise, all_in };
pub const action_count = 6;

pub const ActionDistribution = struct {
    probabilities: [action_count]f64 = [_]f64{0.0} ** action_count,
    bet_to: u64 = 0,
    raise_to: u64 = 0,

    pub fn probability(self: ActionDistribution, action: PolicyAction) f64 {
        return self.probabilities[@intFromEnum(action)];
    }

    pub fn normalize(self: *ActionDistribution, legal: poker.LegalActions) void {
        const mask = legalMask(legal);
        var total: f64 = 0.0;
        for (&self.probabilities, 0..) |*weight, index| {
            if (!mask[index] or !std.math.isFinite(weight.*) or weight.* < 0.0) weight.* = 0.0;
            total += weight.*;
        }
        if (total == 0.0) {
            var count: u8 = 0;
            for (mask) |allowed| if (allowed) {
                count += 1;
            };
            if (count == 0) return;
            const equal = 1.0 / @as(f64, @floatFromInt(count));
            for (&self.probabilities, 0..) |*weight, index| if (mask[index]) {
                weight.* = equal;
            };
        } else {
            for (&self.probabilities) |*weight| weight.* /= total;
        }
        self.bet_to = if (legal.bet) std.math.clamp(self.bet_to, legal.min_bet, legal.max_to) else 0;
        self.raise_to = if (legal.raise) std.math.clamp(self.raise_to, legal.min_raise_to, legal.max_to) else 0;
    }

    pub fn sample(self: ActionDistribution, rng: *Rng) error{NoLegalAction}!poker.Action {
        var total: f64 = 0.0;
        for (self.probabilities) |probability_value| total += probability_value;
        if (total <= 0.0) return error.NoLegalAction;
        const unit = @as(f64, @floatFromInt(rng.nextU64() >> 11)) / 9007199254740992.0;
        var cumulative: f64 = 0.0;
        var chosen: ?PolicyAction = null;
        for (self.probabilities, 0..) |probability_value, index| {
            if (probability_value > 0.0) chosen = @enumFromInt(index);
            cumulative += probability_value / total;
            if (unit < cumulative) {
                chosen = @enumFromInt(index);
                break;
            }
        }
        return switch (chosen orelse return error.NoLegalAction) {
            .fold => .fold,
            .check => .check,
            .call => .call,
            .bet => .{ .bet = self.bet_to },
            .raise => .{ .raise_to = self.raise_to },
            .all_in => .all_in,
        };
    }
};

/// Runtime policy interface. Policy-owned estimates are explicitly inputs;
/// implementations receive observations, never TrueGameState.
pub const Policy = union(enum) {
    random: RandomPolicy,
    passive: PassivePolicy,
    aggressive: AggressivePolicy,
    equity: EquityPolicy,
    pot_odds: PotOddsPolicy,
    range_aware: RangeAwarePolicy,
    rule_based: RuleBasedPolicy,

    pub fn actionDistribution(self: Policy, view: *const observation.PlayerObservation, legal: poker.LegalActions, rng: *Rng) ActionDistribution {
        return switch (self) {
            inline else => |implementation| implementation.actionDistribution(view, legal, rng),
        };
    }
};

pub const RandomPolicy = struct {
    pub fn actionDistribution(_: RandomPolicy, _: *const observation.PlayerObservation, legal: poker.LegalActions, _: *Rng) ActionDistribution {
        var result = sized([_]f64{0.0} ** action_count, legal, 0.5);
        result.probabilities = [_]f64{1.0} ** action_count;
        result.normalize(legal);
        return result;
    }
};

pub const PassivePolicy = struct {
    pub fn actionDistribution(_: PassivePolicy, _: *const observation.PlayerObservation, legal: poker.LegalActions, _: *Rng) ActionDistribution {
        var result = sized(.{ 0.6, 5.0, 5.0, 0.3, 0.2, 0.1 }, legal, 0.33);
        result.normalize(legal);
        return result;
    }
};

pub const AggressivePolicy = struct {
    pot_fraction: f64 = 0.75,
    pub fn actionDistribution(self: AggressivePolicy, _: *const observation.PlayerObservation, legal: poker.LegalActions, _: *Rng) ActionDistribution {
        var result = sized(.{ 0.15, 0.8, 1.0, 5.0, 5.0, 1.5 }, legal, self.pot_fraction);
        result.normalize(legal);
        return result;
    }
};

pub const EquityPolicy = struct {
    estimated_equity: f64,
    pub fn actionDistribution(self: EquityPolicy, _: *const observation.PlayerObservation, legal: poker.LegalActions, _: *Rng) ActionDistribution {
        const equity = std.math.clamp(self.estimated_equity, 0.0, 1.0);
        var weights = [_]f64{0.0} ** action_count;
        weights[@intFromEnum(PolicyAction.fold)] = 1.0 - equity;
        weights[@intFromEnum(PolicyAction.check)] = 0.5 + equity;
        weights[@intFromEnum(PolicyAction.call)] = equity * 2.0;
        weights[@intFromEnum(PolicyAction.bet)] = equity * equity * 3.0;
        weights[@intFromEnum(PolicyAction.raise)] = equity * equity * 3.0;
        weights[@intFromEnum(PolicyAction.all_in)] = if (equity >= 0.8) equity else 0.05 * equity;
        var result = sized(weights, legal, 0.66);
        result.normalize(legal);
        return result;
    }
};

pub const PotOddsPolicy = struct {
    estimated_equity: f64,
    margin: f64 = 0.02,
    pub fn actionDistribution(self: PotOddsPolicy, view: *const observation.PlayerObservation, legal: poker.LegalActions, _: *Rng) ActionDistribution {
        const denominator = view.pot + legal.amount_to_call;
        const required = if (denominator == 0) 0.0 else @as(f64, @floatFromInt(legal.amount_to_call)) / @as(f64, @floatFromInt(denominator));
        const edge = self.estimated_equity - required;
        var weights = [_]f64{0.0} ** action_count;
        weights[@intFromEnum(PolicyAction.check)] = 3.0;
        weights[@intFromEnum(PolicyAction.fold)] = if (edge < -self.margin) 5.0 else 0.2;
        weights[@intFromEnum(PolicyAction.call)] = if (edge >= -self.margin) 4.0 else 0.2;
        weights[@intFromEnum(PolicyAction.bet)] = if (edge > 0.15) 3.0 else 0.3;
        weights[@intFromEnum(PolicyAction.raise)] = if (edge > 0.15) 3.0 else 0.2;
        weights[@intFromEnum(PolicyAction.all_in)] = if (edge > 0.35) 1.0 else 0.02;
        var result = sized(weights, legal, 0.5);
        result.normalize(legal);
        return result;
    }
};

pub const RangeAwarePolicy = struct {
    equity_vs_range: f64,
    relevant_combos: u16,
    pub fn actionDistribution(self: RangeAwarePolicy, view: *const observation.PlayerObservation, legal: poker.LegalActions, rng: *Rng) ActionDistribution {
        // Sparse ranges are treated conservatively by shrinking the estimate
        // toward 50%; range construction remains outside the policy boundary.
        const confidence = @min(1.0, @as(f64, @floatFromInt(self.relevant_combos)) / 100.0);
        const adjusted = 0.5 + (self.equity_vs_range - 0.5) * confidence;
        return (PotOddsPolicy{ .estimated_equity = adjusted, .margin = 0.03 }).actionDistribution(view, legal, rng);
    }
};

pub const RuleBasedPolicy = struct {
    strong_equity: f64 = 0.68,
    playable_equity: f64 = 0.42,
    estimated_equity: f64,
    pub fn actionDistribution(self: RuleBasedPolicy, _: *const observation.PlayerObservation, legal: poker.LegalActions, _: *Rng) ActionDistribution {
        var weights = [_]f64{0.0} ** action_count;
        if (self.estimated_equity >= self.strong_equity) {
            weights = .{ 0.0, 1.0, 1.0, 5.0, 5.0, 0.8 };
        } else if (self.estimated_equity >= self.playable_equity) {
            weights = .{ 0.5, 5.0, 4.0, 0.8, 0.5, 0.05 };
        } else {
            weights = .{ 6.0, 4.0, 0.5, 0.1, 0.0, 0.0 };
        }
        var result = sized(weights, legal, 0.5);
        result.normalize(legal);
        return result;
    }
};

fn legalMask(legal: poker.LegalActions) [action_count]bool {
    return .{ legal.fold, legal.check, legal.call, legal.bet, legal.raise, legal.all_in };
}

fn sized(weights: [action_count]f64, legal: poker.LegalActions, fraction: f64) ActionDistribution {
    const clamped = std.math.clamp(fraction, 0.0, 1.0);
    return .{
        .probabilities = weights,
        .bet_to = if (legal.bet) interpolate(legal.min_bet, legal.max_to, clamped) else 0,
        .raise_to = if (legal.raise) interpolate(legal.min_raise_to, legal.max_to, clamped) else 0,
    };
}

fn interpolate(minimum: u64, maximum: u64, fraction: f64) u64 {
    if (maximum <= minimum) return minimum;
    const span: f64 = @floatFromInt(maximum - minimum);
    return minimum + @as(u64, @intFromFloat(@floor(span * fraction)));
}

fn testObservation() !observation.PlayerObservation {
    var config = poker.Config{ .player_count = 2, .button = 0, .small_blind = 5, .big_blind = 10, .stacks = [_]u64{0} ** poker.MAX_PLAYERS };
    config.stacks[0] = 100;
    config.stacks[1] = 100;
    const truth = try poker.State.init(config, 101);
    return observation.observe(&truth, truth.currentActor().?, .player_view, 0);
}

test "all policies normalize over legal actions only" {
    const view = try testObservation();
    var rng = Rng.init(1);
    const policies = [_]Policy{
        .{ .random = .{} },                               .{ .passive = .{} },                           .{ .aggressive = .{} },
        .{ .equity = .{ .estimated_equity = 0.7 } },      .{ .pot_odds = .{ .estimated_equity = 0.4 } }, .{ .range_aware = .{ .equity_vs_range = 0.6, .relevant_combos = 80 } },
        .{ .rule_based = .{ .estimated_equity = 0.55 } },
    };
    for (policies) |policy| {
        const distribution = policy.actionDistribution(&view, view.legal, &rng);
        var total: f64 = 0.0;
        for (distribution.probabilities, 0..) |value, index| {
            total += value;
            if (!legalMask(view.legal)[index]) try std.testing.expectEqual(@as(f64, 0.0), value);
        }
        try std.testing.expectApproxEqAbs(@as(f64, 1.0), total, 0.0000001);
    }
}

test "policy sampling is deterministic and returns legal actions" {
    const view = try testObservation();
    var first_rng = Rng.init(99);
    var second_rng = Rng.init(99);
    const distribution = (RandomPolicy{}).actionDistribution(&view, view.legal, &first_rng);
    for (0..100) |_| {
        const first = try distribution.sample(&first_rng);
        const second = try distribution.sample(&second_rng);
        try std.testing.expectEqualDeep(first, second);
    }
}

test "pot odds policy folds weak equity and continues profitable equity" {
    const view = try testObservation();
    var rng = Rng.init(3);
    const weak = (PotOddsPolicy{ .estimated_equity = 0.05 }).actionDistribution(&view, view.legal, &rng);
    const strong = (PotOddsPolicy{ .estimated_equity = 0.8 }).actionDistribution(&view, view.legal, &rng);
    try std.testing.expect(weak.probability(.fold) > weak.probability(.call));
    try std.testing.expect(strong.probability(.call) > strong.probability(.fold));
}

test "short stack below minimum raise normalizes without illegal raise" {
    const view = try testObservation();
    var rng = Rng.init(4);
    const legal = poker.LegalActions{
        .fold = true,
        .call = true,
        .all_in = true,
        .amount_to_call = 20,
        .min_raise_to = 40,
        .max_to = 25,
    };
    const distribution = (AggressivePolicy{}).actionDistribution(&view, legal, &rng);
    try std.testing.expectEqual(@as(f64, 0.0), distribution.probability(.raise));
    try std.testing.expectEqual(@as(u64, 0), distribution.raise_to);
}
