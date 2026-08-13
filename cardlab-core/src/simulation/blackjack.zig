const std = @import("std");
const Rng = @import("../rng.zig").Rng;
const rng_algorithm = @import("../rng.zig").algorithm;
const bj = @import("../blackjack/root.zig");
const RunningStats = @import("stats.zig").RunningStats;

pub const Policy = enum { passive, aggressive, basic, random };

pub const Result = struct {
    seed: u64,
    algorithm: []const u8 = rng_algorithm,
    experiment_id: u64,
    first_trial: u64,
    stats: RunningStats = .{},

    pub fn trials(self: Result) u64 {
        return self.stats.count;
    }
    pub fn meanPayoff(self: Result) f64 {
        return self.stats.mean;
    }
    pub fn ev(self: Result) f64 {
        return self.stats.mean;
    }
    pub fn variance(self: Result) f64 {
        return self.stats.variance();
    }
    pub fn standardDeviation(self: Result) f64 {
        return self.stats.standardDeviation();
    }
    pub fn standardError(self: Result) f64 {
        return self.stats.standardError();
    }
    pub fn confidence95(self: Result) @import("../calculation.zig").ConfidenceInterval {
        return self.stats.confidence95();
    }

    pub fn merge(self: *Result, other: Result) error{IncompatibleResult}!void {
        if (self.seed != other.seed or self.experiment_id != other.experiment_id or !std.mem.eql(u8, self.algorithm, other.algorithm))
            return error.IncompatibleResult;
        self.first_trial = @min(self.first_trial, other.first_trial);
        self.stats.merge(other.stats);
    }
};

pub const ActionComparison = struct {
    rules: bj.BlackjackRules = .{},
    action: bj.Action,
    continuation: Policy = .basic,
    trials: u64,
    seed: u64,
};

pub const RulesComparison = struct {
    first: bj.BlackjackRules,
    second: bj.BlackjackRules,
    policy: Policy = .basic,
    trials: u64,
    seed: u64,
};

pub const PolicyComparison = struct {
    rules: bj.BlackjackRules = .{},
    first: Policy,
    second: Policy,
    trials: u64,
    seed: u64,
};

pub const ComparisonResult = struct { first: Result, second: Result };

/// Runs a deterministic partition. `first_trial` makes worker partitions merge
/// to the same logical result as a single run because every trial has its own
/// seed derived from (base seed, absolute trial index).
pub fn compareActionPartition(config: ActionComparison, first_trial: u64, count: u64) !Result {
    var result = Result{ .seed = config.seed, .experiment_id = actionId(config), .first_trial = first_trial };
    for (first_trial..first_trial + count) |index| {
        const payoff = try runTrial(config.rules, config.continuation, config.action, trialSeed(config.seed, index));
        result.stats.add(payoff);
    }
    return result;
}

pub fn compareAction(config: ActionComparison) !Result {
    return compareActionPartition(config, 0, config.trials);
}

pub fn compareRules(config: RulesComparison) !ComparisonResult {
    return .{
        .first = try runPolicyPartition(config.first, config.policy, config.seed, rulesId(config.first, config.policy), 0, config.trials),
        .second = try runPolicyPartition(config.second, config.policy, config.seed, rulesId(config.second, config.policy), 0, config.trials),
    };
}

pub fn comparePolicies(config: PolicyComparison) !ComparisonResult {
    return .{
        .first = try runPolicyPartition(config.rules, config.first, config.seed, rulesId(config.rules, config.first), 0, config.trials),
        .second = try runPolicyPartition(config.rules, config.second, config.seed, rulesId(config.rules, config.second), 0, config.trials),
    };
}

pub fn runPolicyPartition(rules: bj.BlackjackRules, policy: Policy, seed: u64, experiment_id: u64, first_trial: u64, count: u64) !Result {
    var result = Result{ .seed = seed, .experiment_id = experiment_id, .first_trial = first_trial };
    for (first_trial..first_trial + count) |index| result.stats.add(try runTrial(rules, policy, null, trialSeed(seed, index)));
    return result;
}

fn runTrial(rules: bj.BlackjackRules, policy: Policy, first_action: ?bj.Action, seed: u64) !f64 {
    var rng = Rng.init(seed);
    const shoe = try bj.Shoe.init(rules, &rng);
    // Twice the payout denominator keeps blackjack and surrender credits integral.
    const wager: i64 = 2 * @as(i64, rules.blackjack_payout.denominator);
    var round = try bj.Round.init(rules, shoe, 1_000_000, wager);
    var first_pending = first_action != null;
    while (round.phase == .player_turn) {
        const legal = round.legalActions();
        var action: bj.Action = undefined;
        if (first_pending and legal.contains(first_action.?)) {
            action = first_action.?;
            first_pending = false;
        } else {
            first_pending = false;
            action = choose(policy, &round, legal, &rng);
        }
        try round.apply(action);
    }
    return @as(f64, @floatFromInt(round.netProfit())) / @as(f64, @floatFromInt(wager));
}

fn choose(policy: Policy, round: *const bj.Round, legal: bj.engine.LegalActions, rng: *Rng) bj.Action {
    const hand = round.player_hands[round.current_hand];
    const total = hand.value().total;
    return switch (policy) {
        .passive => if (total >= 12 or !legal.hit) .stand else .hit,
        .aggressive => if (legal.double) .double else if (legal.split) .split else if (total < 19 and legal.hit) .hit else .stand,
        .basic => blk: {
            if (legal.surrender and total == 16 and cardValue(round.dealer.cards[0].rank()) >= 9) break :blk .surrender;
            if (legal.split and (hand.isPairOfAces() or cardValue(hand.cards[0].rank()) == 8)) break :blk .split;
            if (legal.double and (total == 10 or total == 11)) break :blk .double;
            if (total < 17 and legal.hit) break :blk .hit;
            break :blk .stand;
        },
        .random => blk: {
            var actions: [5]bj.Action = undefined;
            var n: usize = 0;
            inline for (.{ bj.Action.hit, .stand, .double, .split, .surrender }) |action| if (legal.contains(action)) {
                actions[n] = action;
                n += 1;
            };
            break :blk actions[@intCast(rng.uniformBelow(@intCast(n)))];
        },
    };
}

fn cardValue(rank: @import("../card.zig").Rank) u8 {
    return switch (rank) {
        .ace => 11,
        .ten, .jack, .queen, .king => 10,
        else => @as(u8, @intFromEnum(rank)) + 2,
    };
}

fn trialSeed(seed: u64, index: u64) u64 {
    var mixer = Rng.init(seed ^ (index *% 0x9e3779b97f4a7c15));
    return mixer.nextU64();
}

fn rulesId(rules: bj.BlackjackRules, policy: Policy) u64 {
    var value: u64 = @intFromEnum(policy);
    value = value *% 131 + rules.decks;
    value = value *% 131 + @intFromEnum(rules.dealer_soft_17);
    value = value *% 131 + @intFromEnum(rules.double_rule);
    value = value *% 131 + @intFromBool(rules.double_after_split);
    value = value *% 131 + rules.maximum_splits;
    value = value *% 131 + @intFromBool(rules.resplit_aces);
    value = value *% 131 + @intFromBool(rules.hit_split_aces);
    value = value *% 131 + @intFromEnum(rules.surrender);
    value = value *% 131 + @intFromBool(rules.dealer_peek);
    value = value *% 131 + rules.shoe_penetration_percent;
    value = value *% 131 + @as(u64, @intCast(rules.blackjack_payout.numerator));
    value = value *% 131 + @as(u64, @intCast(rules.blackjack_payout.denominator));
    return value;
}

fn actionId(config: ActionComparison) u64 {
    return rulesId(config.rules, config.continuation) *% 7 + @intFromEnum(config.action);
}

test "blackjack simulation is deterministic" {
    const config = ActionComparison{ .rules = .{ .decks = 1 }, .action = .stand, .trials = 50, .seed = 9182 };
    const first = try compareAction(config);
    const second = try compareAction(config);
    try std.testing.expectEqual(first.stats.count, second.stats.count);
    try std.testing.expectEqual(first.stats.mean, second.stats.mean);
    try std.testing.expectEqual(first.stats.m2, second.stats.m2);
    try std.testing.expectEqualStrings(rng_algorithm, first.algorithm);
}

test "worker partitions merge to single-run statistics" {
    const config = ActionComparison{ .rules = .{ .decks = 1 }, .action = .hit, .trials = 80, .seed = 77 };
    const whole = try compareAction(config);
    var left = try compareActionPartition(config, 0, 31);
    const right = try compareActionPartition(config, 31, 49);
    try left.merge(right);
    try std.testing.expectEqual(whole.stats.count, left.stats.count);
    try std.testing.expectApproxEqAbs(whole.meanPayoff(), left.meanPayoff(), 1e-12);
    try std.testing.expectApproxEqAbs(whole.variance(), left.variance(), 1e-12);
}

test "policy and rules comparisons report complete uncertainty statistics" {
    const policies = try comparePolicies(.{ .rules = .{ .decks = 1 }, .first = .passive, .second = .aggressive, .trials = 20, .seed = 2 });
    try std.testing.expectEqual(@as(u64, 20), policies.first.trials());
    try std.testing.expect(policies.first.standardDeviation() >= 0);
    try std.testing.expect(policies.first.confidence95().level == 0.95);
    const rules = try compareRules(.{ .first = .{ .decks = 1, .dealer_soft_17 = .stand }, .second = .{ .decks = 1, .dealer_soft_17 = .hit }, .trials = 20, .seed = 3 });
    try std.testing.expectEqual(@as(u64, 20), rules.second.trials());
}
