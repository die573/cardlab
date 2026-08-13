const std = @import("std");
const calculation = @import("../calculation.zig");

pub const Action = enum(u1) { pass, bet };
pub const information_set_count = 12;

pub const InformationSet = struct {
    regret_sum: [2]f64 = .{ 0.0, 0.0 },
    strategy_sum: [2]f64 = .{ 0.0, 0.0 },

    pub fn strategy(self: *const InformationSet, realization_weight: f64) WeightedStrategy {
        var result = [2]f64{
            @max(0.0, self.regret_sum[0]),
            @max(0.0, self.regret_sum[1]),
        };
        const normalizer = result[0] + result[1];
        if (normalizer > 0.0) {
            result[0] /= normalizer;
            result[1] /= normalizer;
        } else {
            result = .{ 0.5, 0.5 };
        }
        return .{ .probabilities = result, .realization_weight = realization_weight };
    }

    pub fn averageStrategy(self: *const InformationSet) [2]f64 {
        const normalizer = self.strategy_sum[0] + self.strategy_sum[1];
        if (normalizer > 0.0)
            return .{ self.strategy_sum[0] / normalizer, self.strategy_sum[1] / normalizer };
        return .{ 0.5, 0.5 };
    }
};

const WeightedStrategy = struct {
    probabilities: [2]f64,
    realization_weight: f64,
};

pub const Trainer = struct {
    information_sets: [information_set_count]InformationSet = [_]InformationSet{.{}} ** information_set_count,
    iterations: u64 = 0,
    utility_sum: f64 = 0.0,

    pub fn train(self: *Trainer, iterations: u64) IterationStats {
        const before_utility = self.utility_sum;
        var iteration: u64 = 0;
        while (iteration < iterations) : (iteration += 1) {
            var iteration_utility: f64 = 0.0;
            var deals: u8 = 0;
            for (0..3) |first| for (0..3) |second| {
                if (first == second) continue;
                iteration_utility += self.cfr(.{ @intCast(first), @intCast(second) }, .root, 1.0, 1.0);
                deals += 1;
            };
            self.utility_sum += iteration_utility / @as(f64, @floatFromInt(deals));
            self.iterations += 1;
        }
        return .{
            .calculation_type = .policy_output,
            .iterations = iterations,
            .total_iterations = self.iterations,
            .mean_player_zero_utility = if (iterations == 0) 0.0 else (self.utility_sum - before_utility) / @as(f64, @floatFromInt(iterations)),
        };
    }

    pub fn averageStrategy(self: *const Trainer, card: u2, history: History) [2]f64 {
        return self.information_sets[infoIndex(card, history)].averageStrategy();
    }

    fn cfr(self: *Trainer, cards: [2]u2, history: History, reach_zero: f64, reach_one: f64) f64 {
        if (terminalUtility(cards, history)) |utility| return utility;

        const player: u1 = @intCast(historyLength(history) % 2);
        const reach = if (player == 0) reach_zero else reach_one;
        const opponent_reach = if (player == 0) reach_one else reach_zero;
        const node = &self.information_sets[infoIndex(cards[player], history)];
        const weighted_strategy = node.strategy(reach);
        const strategy = weighted_strategy.probabilities;
        node.strategy_sum[0] += weighted_strategy.realization_weight * strategy[0];
        node.strategy_sum[1] += weighted_strategy.realization_weight * strategy[1];

        var action_utility: [2]f64 = undefined;
        var node_utility: f64 = 0.0;
        for (0..2) |action_index| {
            const action: Action = @enumFromInt(action_index);
            const next_history = append(history, action);
            action_utility[action_index] = if (player == 0)
                -self.cfr(cards, next_history, reach_zero * strategy[action_index], reach_one)
            else
                -self.cfr(cards, next_history, reach_zero, reach_one * strategy[action_index]);
            node_utility += strategy[action_index] * action_utility[action_index];
        }

        for (0..2) |action_index|
            node.regret_sum[action_index] += opponent_reach * (action_utility[action_index] - node_utility);
        return node_utility;
    }
};

pub const IterationStats = struct {
    calculation_type: calculation.CalculationType,
    iterations: u64,
    total_iterations: u64,
    mean_player_zero_utility: f64,
};

pub const History = enum(u4) {
    root,
    p,
    b,
    pp,
    pb,
    bp,
    bb,
    pbp,
    pbb,
};

fn historyLength(history: History) u2 {
    return switch (history) {
        .root => 0,
        .p, .b => 1,
        .pp, .pb, .bp, .bb => 2,
        .pbp, .pbb => 3,
    };
}

fn append(history: History, action: Action) History {
    return switch (history) {
        .root => if (action == .pass) .p else .b,
        .p => if (action == .pass) .pp else .pb,
        .b => if (action == .pass) .bp else .bb,
        .pb => if (action == .pass) .pbp else .pbb,
        else => unreachable,
    };
}

fn infoIndex(card: u2, history: History) usize {
    std.debug.assert(card < 3);
    const history_slot: usize = switch (history) {
        .root => 0,
        .p => 1,
        .b => 2,
        .pb => 3,
        else => unreachable,
    };
    return history_slot * 3 + card;
}

/// Returns utility to the player whose turn would be next at this terminal.
fn terminalUtility(cards: [2]u2, history: History) ?f64 {
    const next_player: u1 = @intCast(historyLength(history) % 2);
    return switch (history) {
        .pp => if (cards[next_player] > cards[1 - next_player]) 1.0 else -1.0,
        .bp, .pbp => 1.0,
        .bb, .pbb => if (cards[next_player] > cards[1 - next_player]) 2.0 else -2.0,
        else => null,
    };
}

test "regret matching starts uniform and normalizes positive regrets" {
    var node = InformationSet{};
    try std.testing.expectEqual([2]f64{ 0.5, 0.5 }, node.strategy(1.0).probabilities);
    node.regret_sum = .{ -2.0, 6.0 };
    try std.testing.expectEqual([2]f64{ 0.0, 1.0 }, node.strategy(1.0).probabilities);
}

test "Kuhn CFR approaches the known first-player game value" {
    var trainer = Trainer{};
    const stats = trainer.train(100_000);
    try std.testing.expectEqual(calculation.CalculationType.policy_output, stats.calculation_type);
    // Nash value is -1/18 to player zero.
    try std.testing.expectApproxEqAbs(@as(f64, -1.0 / 18.0), stats.mean_player_zero_utility, 0.01);

    for (0..3) |card| {
        const strategy = trainer.averageStrategy(@intCast(card), .root);
        try std.testing.expectApproxEqAbs(@as(f64, 1.0), strategy[0] + strategy[1], 0.000001);
    }
}
