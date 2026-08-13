const std = @import("std");
const calculation = @import("../calculation.zig");
const Rng = @import("../rng.zig").Rng;

/// Two-player limit Leduc poker: a six-card deck (two cards at each of three
/// ranks), one private card per player, one public card, antes of one, and two
/// betting rounds with bet sizes two and four. This is not a Hold'em solver.
pub const Action = enum(u2) { fold, check_call, bet_raise };
pub const action_count = 3;
pub const raise_cap: u2 = 2;
pub const node_capacity: usize = 512;

pub const Deal = struct {
    private: [2]u3,
    public: u3,

    pub fn privateRank(self: Deal, player: u1) u2 {
        return @intCast(self.private[player] / 2);
    }
    pub fn publicRank(self: Deal) u2 {
        return @intCast(self.public / 2);
    }
};

pub const Game = struct {
    round: u1 = 0,
    actor: u1 = 0,
    contributions: [2]u8 = .{ 1, 1 },
    round_contributions: [2]u8 = .{ 0, 0 },
    current_bet: u8 = 0,
    raises: u2 = 0,
    checks: u2 = 0,
    folded: ?u1 = null,
    terminal: bool = false,

    pub fn legalMask(self: Game) [action_count]bool {
        if (self.terminal) return .{ false, false, false };
        const owed = self.current_bet - self.round_contributions[self.actor];
        return .{ owed > 0, true, self.raises < raise_cap };
    }

    pub fn apply(self: Game, action: Action) error{IllegalAction}!Game {
        if (!self.legalMask()[@intFromEnum(action)]) return error.IllegalAction;
        var next = self;
        switch (action) {
            .fold => {
                next.folded = self.actor;
                next.terminal = true;
            },
            .check_call => {
                const owed = self.current_bet - self.round_contributions[self.actor];
                if (owed > 0) {
                    next.contributions[self.actor] += owed;
                    next.round_contributions[self.actor] += owed;
                    next.finishRound();
                } else {
                    next.checks += 1;
                    if (next.checks == 2) next.finishRound() else next.actor = 1 - self.actor;
                }
            },
            .bet_raise => {
                const target = self.current_bet + betSize(self.round);
                const amount = target - self.round_contributions[self.actor];
                next.contributions[self.actor] += amount;
                next.round_contributions[self.actor] = target;
                next.current_bet = target;
                next.raises += 1;
                next.checks = 0;
                next.actor = 1 - self.actor;
            },
        }
        return next;
    }

    fn finishRound(self: *Game) void {
        if (self.round == 0) {
            self.round = 1;
            self.actor = 0;
            self.round_contributions = .{ 0, 0 };
            self.current_bet = 0;
            self.raises = 0;
            self.checks = 0;
        } else {
            self.terminal = true;
        }
    }
};

pub const InformationSet = struct {
    used: bool = false,
    key: u32 = 0,
    legal: [action_count]bool = .{ false, false, false },
    regret_sum: [action_count]f64 = [_]f64{0.0} ** action_count,
    strategy_sum: [action_count]f64 = [_]f64{0.0} ** action_count,

    pub fn currentStrategy(self: *const InformationSet) [action_count]f64 {
        var result = [_]f64{0.0} ** action_count;
        var normalizer: f64 = 0.0;
        var legal_count: u8 = 0;
        for (0..action_count) |index| {
            if (!self.legal[index]) continue;
            legal_count += 1;
            result[index] = @max(0.0, self.regret_sum[index]);
            normalizer += result[index];
        }
        if (normalizer > 0.0) {
            for (0..action_count) |index| if (self.legal[index]) {
                result[index] /= normalizer;
            };
        } else if (legal_count > 0) {
            const equal = 1.0 / @as(f64, @floatFromInt(legal_count));
            for (0..action_count) |index| if (self.legal[index]) {
                result[index] = equal;
            };
        }
        return result;
    }

    pub fn averageStrategy(self: *const InformationSet) [action_count]f64 {
        var result = [_]f64{0.0} ** action_count;
        var normalizer: f64 = 0.0;
        for (0..action_count) |index| if (self.legal[index]) {
            normalizer += self.strategy_sum[index];
        };
        if (normalizer > 0.0) {
            for (0..action_count) |index| if (self.legal[index]) {
                result[index] = self.strategy_sum[index] / normalizer;
            };
            return result;
        }
        return self.currentStrategy();
    }
};

pub const IterationStats = struct {
    calculation_type: calculation.CalculationType = .policy_output,
    iterations: u64,
    total_iterations: u64,
    deals_traversed: u64,
    information_sets: u16,
    mean_player_zero_utility: f64,
};

pub const Trainer = struct {
    nodes: [node_capacity]InformationSet = [_]InformationSet{.{}} ** node_capacity,
    information_set_count: u16 = 0,
    iterations: u64 = 0,
    utility_sum: f64 = 0.0,

    /// Full chance enumeration: all 6P3 = 120 physical deals per iteration.
    pub fn train(self: *Trainer, iterations: u64) IterationStats {
        const before = self.utility_sum;
        var completed: u64 = 0;
        while (completed < iterations) : (completed += 1) {
            var utility: f64 = 0.0;
            var deals: u16 = 0;
            for (0..6) |first| for (0..6) |second| {
                if (first == second) continue;
                for (0..6) |public| {
                    if (public == first or public == second) continue;
                    utility += self.cfr(.{
                        .private = .{ @intCast(first), @intCast(second) },
                        .public = @intCast(public),
                    }, .{}, 1.0, 1.0);
                    deals += 1;
                }
            };
            std.debug.assert(deals == 120);
            self.utility_sum += utility / 120.0;
            self.iterations += 1;
        }
        return self.stats(iterations, iterations * 120, before);
    }

    /// Chance-sampled CFR variant for reproducible research runs.
    pub fn trainSampled(self: *Trainer, iterations: u64, rng: *Rng) IterationStats {
        const before = self.utility_sum;
        var completed: u64 = 0;
        while (completed < iterations) : (completed += 1) {
            var cards = [6]u3{ 0, 1, 2, 3, 4, 5 };
            var remaining: usize = cards.len;
            while (remaining > 1) {
                const other: usize = @intCast(rng.uniformBelow(@intCast(remaining)));
                remaining -= 1;
                std.mem.swap(u3, &cards[remaining], &cards[other]);
            }
            self.utility_sum += self.cfr(.{ .private = .{ cards[0], cards[1] }, .public = cards[2] }, .{}, 1.0, 1.0);
            self.iterations += 1;
        }
        return self.stats(iterations, iterations, before);
    }

    pub fn averageStrategy(self: *const Trainer, private_rank: u2, game: Game) ?[action_count]f64 {
        const key = informationKey(private_rank, game, if (game.round == 0) null else 0);
        // A public rank is required on round two; use averageStrategyWithPublic.
        if (game.round == 1) return null;
        if (self.findNode(key)) |node| return node.averageStrategy();
        return null;
    }

    pub fn averageStrategyWithPublic(self: *const Trainer, private_rank: u2, public_rank: u2, game: Game) ?[action_count]f64 {
        const key = informationKey(private_rank, game, public_rank);
        if (self.findNode(key)) |node| return node.averageStrategy();
        return null;
    }

    fn stats(self: *const Trainer, iterations: u64, deals: u64, before: f64) IterationStats {
        return .{
            .iterations = iterations,
            .total_iterations = self.iterations,
            .deals_traversed = deals,
            .information_sets = self.information_set_count,
            .mean_player_zero_utility = if (iterations == 0) 0.0 else (self.utility_sum - before) / @as(f64, @floatFromInt(iterations)),
        };
    }

    fn cfr(self: *Trainer, deal: Deal, game: Game, reach_zero: f64, reach_one: f64) f64 {
        if (game.terminal) return terminalUtility(deal, game);
        const player = game.actor;
        const public_rank: ?u2 = if (game.round == 0) null else deal.publicRank();
        const node = self.getNode(informationKey(deal.privateRank(player), game, public_rank), game.legalMask());
        const strategy = node.currentStrategy();
        const own_reach = if (player == 0) reach_zero else reach_one;
        for (0..action_count) |index| if (node.legal[index]) {
            node.strategy_sum[index] += own_reach * strategy[index];
        };

        var action_utility = [_]f64{0.0} ** action_count;
        var node_utility: f64 = 0.0;
        for (0..action_count) |index| {
            if (!node.legal[index]) continue;
            const next = game.apply(@enumFromInt(index)) catch unreachable;
            action_utility[index] = self.cfr(deal, next, if (player == 0) reach_zero * strategy[index] else reach_zero, if (player == 1) reach_one * strategy[index] else reach_one);
            node_utility += strategy[index] * action_utility[index];
        }
        const opponent_reach = if (player == 0) reach_one else reach_zero;
        const sign: f64 = if (player == 0) 1.0 else -1.0;
        for (0..action_count) |index| if (node.legal[index]) {
            node.regret_sum[index] += opponent_reach * sign * (action_utility[index] - node_utility);
        };
        return node_utility;
    }

    fn getNode(self: *Trainer, key: u32, legal: [action_count]bool) *InformationSet {
        var slot: usize = @intCast((key *% 0x9e3779b1) % node_capacity);
        for (0..node_capacity) |_| {
            const node = &self.nodes[slot];
            if (!node.used) {
                node.* = .{ .used = true, .key = key, .legal = legal };
                self.information_set_count += 1;
                return node;
            }
            if (node.key == key) {
                std.debug.assert(std.meta.eql(node.legal, legal));
                return node;
            }
            slot = (slot + 1) % node_capacity;
        }
        @panic("Leduc information-set capacity exceeded");
    }

    fn findNode(self: *const Trainer, key: u32) ?*const InformationSet {
        var slot: usize = @intCast((key *% 0x9e3779b1) % node_capacity);
        for (0..node_capacity) |_| {
            const node = &self.nodes[slot];
            if (!node.used) return null;
            if (node.key == key) return node;
            slot = (slot + 1) % node_capacity;
        }
        return null;
    }
};

fn betSize(round: u1) u8 {
    return if (round == 0) 2 else 4;
}

fn informationKey(private_rank: u2, game: Game, public_rank: ?u2) u32 {
    var key: u32 = private_rank;
    key |= @as(u32, if (public_rank) |rank| rank + 1 else 0) << 2;
    key |= @as(u32, game.round) << 4;
    key |= @as(u32, game.actor) << 5;
    key |= @as(u32, game.contributions[0]) << 6;
    key |= @as(u32, game.contributions[1]) << 10;
    key |= @as(u32, game.round_contributions[0]) << 14;
    key |= @as(u32, game.round_contributions[1]) << 18;
    key |= @as(u32, game.current_bet) << 22;
    key |= @as(u32, game.raises) << 26;
    key |= @as(u32, game.checks) << 28;
    return key;
}

fn terminalUtility(deal: Deal, game: Game) f64 {
    std.debug.assert(game.terminal);
    const pot: u8 = game.contributions[0] + game.contributions[1];
    if (game.folded) |folder| {
        if (folder == 0) return -@as(f64, @floatFromInt(game.contributions[0]));
        return @as(f64, @floatFromInt(pot - game.contributions[0]));
    }
    const public_rank = deal.publicRank();
    const first_rank = deal.privateRank(0);
    const second_rank = deal.privateRank(1);
    const first_score: u3 = if (first_rank == public_rank) @as(u3, first_rank) + 3 else first_rank;
    const second_score: u3 = if (second_rank == public_rank) @as(u3, second_rank) + 3 else second_rank;
    if (first_score > second_score) return @floatFromInt(pot - game.contributions[0]);
    if (first_score < second_score) return -@as(f64, @floatFromInt(game.contributions[0]));
    return @as(f64, @floatFromInt(pot)) / 2.0 - @as(f64, @floatFromInt(game.contributions[0]));
}

test "Leduc legal actions and round transitions obey fixed limit" {
    var game = Game{};
    try std.testing.expectEqual([3]bool{ false, true, true }, game.legalMask());
    game = try game.apply(.bet_raise);
    try std.testing.expectEqual([3]bool{ true, true, true }, game.legalMask());
    game = try game.apply(.bet_raise);
    try std.testing.expectEqual([3]bool{ true, true, false }, game.legalMask());
    game = try game.apply(.check_call);
    try std.testing.expectEqual(@as(u1, 1), game.round);
    try std.testing.expectEqual(@as(u1, 0), game.actor);
}

test "Leduc showdown ranks pairs above high cards and splits ties" {
    var game = Game{ .round = 1, .terminal = true, .contributions = .{ 5, 5 } };
    const paired = Deal{ .private = .{ 0, 4 }, .public = 1 };
    try std.testing.expectEqual(@as(f64, 5.0), terminalUtility(paired, game));
    const tie = Deal{ .private = .{ 0, 1 }, .public = 4 };
    try std.testing.expectEqual(@as(f64, 0.0), terminalUtility(tie, game));
    game.folded = 0;
    try std.testing.expectEqual(@as(f64, -5.0), terminalUtility(tie, game));
}

test "Leduc CFR strategies normalize and value stabilizes" {
    var trainer = Trainer{};
    _ = trainer.train(100);
    const later = trainer.train(1500);
    try std.testing.expect(later.information_sets > 0);
    try std.testing.expect(std.math.isFinite(later.mean_player_zero_utility));
    for (&trainer.nodes) |*node| {
        if (!node.used) continue;
        const strategy = node.averageStrategy();
        var total: f64 = 0.0;
        for (strategy, 0..) |probability_value, index| {
            if (node.legal[index]) total += probability_value else try std.testing.expectEqual(@as(f64, 0.0), probability_value);
        }
        try std.testing.expectApproxEqAbs(@as(f64, 1.0), total, 0.000001);
    }
    // A broad convergence guard catches sign/chance/payoff regressions without
    // presenting this abstraction as an unrestricted poker solution.
    try std.testing.expect(later.mean_player_zero_utility > -0.5 and later.mean_player_zero_utility < 0.25);
}

test "chance-sampled Leduc training is deterministic" {
    var first = Trainer{};
    var second = Trainer{};
    var first_rng = Rng.init(404);
    var second_rng = Rng.init(404);
    const first_stats = first.trainSampled(500, &first_rng);
    const second_stats = second.trainSampled(500, &second_rng);
    try std.testing.expectEqual(first_stats.mean_player_zero_utility, second_stats.mean_player_zero_utility);
    try std.testing.expectEqualDeep(first, second);
}
