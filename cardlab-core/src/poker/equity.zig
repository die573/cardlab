const std = @import("std");
const Card = @import("../card.zig").Card;
const CardMask = @import("../card_mask.zig").CardMask;
const Rng = @import("../rng.zig").Rng;
const rng_algorithm = @import("../rng.zig").algorithm;
const calculation = @import("../calculation.zig");
const evaluator = @import("evaluator.zig");
const range_mod = @import("range.zig");
const Range = range_mod.Range;
const Combo = range_mod.Combo;

pub const max_opponents = 8;

pub const Request = struct {
    hero: [2]Card,
    board: []const Card = &.{},
    dead: CardMask = .empty,
    opponent_ranges: []const *const Range,
    simulations: u64 = 100_000,
    seed: u64 = 0,
    exact_threshold: u64 = 2_000_000,
};

pub const Result = struct {
    calculation_type: calculation.CalculationType,
    wins: f64,
    losses: f64,
    ties: f64,
    equity: f64,
    samples: u64,
    variance: ?f64,
    standard_deviation: ?f64,
    standard_error: ?f64,
    confidence_interval: ?calculation.ConfidenceInterval,
    rng_algorithm: ?[]const u8,
    seed: ?u64,
};

pub const EquityError = error{
    InvalidBoard,
    InvalidOpponentCount,
    DuplicateCard,
    EmptyRange,
    NoValidAssignments,
    SimulationsRequired,
};

pub fn calculate(request: Request) EquityError!Result {
    const known = try validateRequest(request);
    const estimate = estimateSearchSpace(request, known);
    if (estimate <= request.exact_threshold)
        return enumerateExact(request, known);
    return simulateMonteCarlo(request, known);
}

pub fn enumerateExact(request: Request, known: CardMask) EquityError!Result {
    var context = ExactContext{
        .request = request,
        .board_count = @intCast(request.board.len),
    };
    for (request.board, 0..) |card, index| context.board[index] = card;
    try context.enumerateOpponents(0, known, 1.0);
    if (context.total_weight <= 0.0) return error.NoValidAssignments;

    return .{
        .calculation_type = .enumerated,
        .wins = context.wins,
        .losses = context.losses,
        .ties = context.ties,
        .equity = context.equity_sum / context.total_weight,
        .samples = context.samples,
        .variance = null,
        .standard_deviation = null,
        .standard_error = null,
        .confidence_interval = null,
        .rng_algorithm = null,
        .seed = null,
    };
}

pub fn simulateMonteCarlo(request: Request, known: CardMask) EquityError!Result {
    if (request.simulations == 0) return error.SimulationsRequired;
    var rng = Rng.init(request.seed);
    var wins: u64 = 0;
    var losses: u64 = 0;
    var ties: u64 = 0;
    var mean: f64 = 0.0;
    var m2: f64 = 0.0;

    var sample_index: u64 = 0;
    while (sample_index < request.simulations) : (sample_index += 1) {
        var opponents: [max_opponents][2]Card = undefined;
        var used: CardMask = undefined;
        var assigned = false;
        for (0..10_000) |_| {
            used = known;
            assigned = true;
            for (request.opponent_ranges, 0..) |opponent_range, opponent_index| {
                const combo = try sampleCombo(opponent_range, known, &rng);
                if (combo.blockedBy(used)) {
                    assigned = false;
                    break;
                }
                opponents[opponent_index] = .{ combo.first, combo.second };
                used = used.unionWith(combo.mask());
            }
            if (assigned) break;
        }
        if (!assigned) return error.NoValidAssignments;

        var board: [5]Card = undefined;
        for (request.board, 0..) |card, index| board[index] = card;
        var board_index = request.board.len;
        while (board_index < 5) : (board_index += 1) {
            const card = randomAvailable(used, &rng);
            board[board_index] = card;
            used = used.unionWith(CardMask.fromCard(card));
        }

        const outcome = compareShowdown(request.hero, board, opponents[0..request.opponent_ranges.len]);
        switch (outcome.kind) {
            .win => wins += 1,
            .loss => losses += 1,
            .tie => ties += 1,
        }
        const count: f64 = @floatFromInt(sample_index + 1);
        const delta = outcome.share - mean;
        mean += delta / count;
        const delta_after = outcome.share - mean;
        m2 += delta * delta_after;
    }

    const sample_count: f64 = @floatFromInt(request.simulations);
    const variance = if (request.simulations > 1) m2 / @as(f64, @floatFromInt(request.simulations - 1)) else 0.0;
    const deviation = @sqrt(variance);
    const standard_error = deviation / @sqrt(sample_count);
    const margin = 1.959963984540054 * standard_error;

    return .{
        .calculation_type = .monte_carlo,
        .wins = @floatFromInt(wins),
        .losses = @floatFromInt(losses),
        .ties = @floatFromInt(ties),
        .equity = mean,
        .samples = request.simulations,
        .variance = variance,
        .standard_deviation = deviation,
        .standard_error = standard_error,
        .confidence_interval = .{
            .low = @max(0.0, mean - margin),
            .high = @min(1.0, mean + margin),
            .level = 0.95,
        },
        .rng_algorithm = rng_algorithm,
        .seed = request.seed,
    };
}

fn validateRequest(request: Request) EquityError!CardMask {
    if (request.board.len > 5) return error.InvalidBoard;
    if (request.opponent_ranges.len == 0 or request.opponent_ranges.len > max_opponents)
        return error.InvalidOpponentCount;

    var known = request.dead;
    known.insert(request.hero[0]) catch return error.DuplicateCard;
    known.insert(request.hero[1]) catch return error.DuplicateCard;
    for (request.board) |card| known.insert(card) catch return error.DuplicateCard;

    for (request.opponent_ranges) |opponent_range| {
        if (opponent_range.filtered(known).comboCount() == 0) return error.EmptyRange;
    }
    return known;
}

fn estimateSearchSpace(request: Request, known: CardMask) u64 {
    const cap = request.exact_threshold +| 1;
    var estimate: u64 = 1;
    for (request.opponent_ranges) |opponent_range| {
        estimate = multiplyCapped(estimate, opponent_range.comboCount(), cap);
    }
    const unavailable = @as(u64, known.count()) + 2 * request.opponent_ranges.len;
    const available = 52 -| unavailable;
    const board_needed = 5 - request.board.len;
    estimate = multiplyCapped(estimate, chooseCapped(available, board_needed, cap), cap);
    return estimate;
}

fn multiplyCapped(a: u64, b: u64, cap: u64) u64 {
    const product: u128 = @as(u128, a) * b;
    return if (product >= cap) cap else @intCast(product);
}

fn chooseCapped(n: u64, k_input: u64, cap: u64) u64 {
    if (k_input > n) return 0;
    const k = @min(k_input, n - k_input);
    var result: u128 = 1;
    var index: u64 = 1;
    while (index <= k) : (index += 1) {
        result = (result * (n - k + index)) / index;
        if (result >= cap) return cap;
    }
    return @intCast(result);
}

const ExactContext = struct {
    request: Request,
    opponents: [max_opponents][2]Card = undefined,
    board: [5]Card = undefined,
    board_count: u3,
    wins: f64 = 0.0,
    losses: f64 = 0.0,
    ties: f64 = 0.0,
    equity_sum: f64 = 0.0,
    total_weight: f64 = 0.0,
    samples: u64 = 0,

    fn enumerateOpponents(self: *ExactContext, opponent_index: usize, used: CardMask, assignment_weight: f64) EquityError!void {
        if (opponent_index == self.request.opponent_ranges.len) {
            return self.enumerateBoard(0, 0, used, assignment_weight);
        }

        var iterator = self.request.opponent_ranges[opponent_index].iterator();
        while (iterator.next()) |weighted| {
            if (weighted.combo.blockedBy(used)) continue;
            self.opponents[opponent_index] = .{ weighted.combo.first, weighted.combo.second };
            try self.enumerateOpponents(
                opponent_index + 1,
                used.unionWith(weighted.combo.mask()),
                assignment_weight * weighted.weight,
            );
        }
    }

    fn enumerateBoard(self: *ExactContext, depth: usize, start: u8, used: CardMask, assignment_weight: f64) EquityError!void {
        const board_needed = 5 - self.board_count;
        if (depth == board_needed) {
            const outcome = compareShowdown(
                self.request.hero,
                self.board,
                self.opponents[0..self.request.opponent_ranges.len],
            );
            switch (outcome.kind) {
                .win => self.wins += assignment_weight,
                .loss => self.losses += assignment_weight,
                .tie => self.ties += assignment_weight,
            }
            self.equity_sum += assignment_weight * outcome.share;
            self.total_weight += assignment_weight;
            self.samples += 1;
            return;
        }

        var card_index = start;
        while (card_index < 52) : (card_index += 1) {
            const card = Card.fromIndexUnchecked(card_index);
            if (used.contains(card)) continue;
            self.board[self.board_count + depth] = card;
            try self.enumerateBoard(
                depth + 1,
                card_index + 1,
                used.unionWith(CardMask.fromCard(card)),
                assignment_weight,
            );
        }
    }
};

const OutcomeKind = enum { win, loss, tie };
const Outcome = struct { kind: OutcomeKind, share: f64 };

fn compareShowdown(hero: [2]Card, board: [5]Card, opponents: []const [2]Card) Outcome {
    const hero_value = evaluator.evaluate7(sevenCards(hero, board)) catch unreachable;
    var best_value = hero_value;
    var winner_count: u8 = 1;
    var hero_is_winner = true;

    for (opponents) |opponent| {
        const opponent_value = evaluator.evaluate7(sevenCards(opponent, board)) catch unreachable;
        if (opponent_value > best_value) {
            best_value = opponent_value;
            winner_count = 1;
            hero_is_winner = false;
        } else if (opponent_value == best_value) {
            winner_count += 1;
        }
    }

    if (!hero_is_winner) return .{ .kind = .loss, .share = 0.0 };
    if (winner_count == 1) return .{ .kind = .win, .share = 1.0 };
    return .{ .kind = .tie, .share = 1.0 / @as(f64, @floatFromInt(winner_count)) };
}

fn sevenCards(hole: [2]Card, board: [5]Card) [7]Card {
    return .{ hole[0], hole[1], board[0], board[1], board[2], board[3], board[4] };
}

fn sampleCombo(opponent_range: *const Range, permanent_known: CardMask, rng: *Rng) EquityError!Combo {
    var total: f64 = 0.0;
    var iterator = opponent_range.iterator();
    while (iterator.next()) |weighted| {
        if (!weighted.combo.blockedBy(permanent_known)) total += weighted.weight;
    }
    if (total <= 0.0) return error.EmptyRange;

    const random_bits = rng.nextU64() >> 11;
    const unit = @as(f64, @floatFromInt(random_bits)) / 9_007_199_254_740_992.0;
    var target = unit * total;
    iterator = opponent_range.iterator();
    var fallback: ?Combo = null;
    while (iterator.next()) |weighted| {
        if (weighted.combo.blockedBy(permanent_known)) continue;
        fallback = weighted.combo;
        if (target < weighted.weight) return weighted.combo;
        target -= weighted.weight;
    }
    return fallback orelse error.EmptyRange;
}

fn randomAvailable(used: CardMask, rng: *Rng) Card {
    const available = CardMask.full.without(used);
    var target = rng.uniformBelow(available.count());
    var iterator = available.iterator();
    while (iterator.next()) |card| {
        if (target == 0) return card;
        target -= 1;
    }
    unreachable;
}

fn parseCards(comptime count: usize, texts: [count][]const u8) ![count]Card {
    var cards: [count]Card = undefined;
    for (texts, 0..) |text, index| cards[index] = try Card.parse(text);
    return cards;
}

test "exact river equity enumerates a forced win" {
    const hero = try parseCards(2, .{ "As", "Ks" });
    const board = try parseCards(5, .{ "Qs", "Js", "Ts", "2d", "3c" });
    var villain = Range.empty();
    try villain.set(try Combo.init(try Card.parse("Ah"), try Card.parse("Ad")), 1.0);
    const ranges = [_]*const Range{&villain};
    const result = try calculate(.{ .hero = hero, .board = &board, .opponent_ranges = &ranges });
    try std.testing.expectEqual(calculation.CalculationType.enumerated, result.calculation_type);
    try std.testing.expectEqual(@as(f64, 1.0), result.equity);
    try std.testing.expectEqual(@as(u64, 1), result.samples);
}

test "exact equity splits a board-playing tie" {
    const hero = try parseCards(2, .{ "2c", "3d" });
    const board = try parseCards(5, .{ "As", "Ks", "Qs", "Js", "Ts" });
    var villain = Range.empty();
    try villain.set(try Combo.init(try Card.parse("4c"), try Card.parse("5d")), 1.0);
    const ranges = [_]*const Range{&villain};
    const result = try calculate(.{ .hero = hero, .board = &board, .opponent_ranges = &ranges });
    try std.testing.expectEqual(@as(f64, 0.5), result.equity);
    try std.testing.expectEqual(@as(f64, 1.0), result.ties);
}

test "monte carlo is deterministic and reports uncertainty" {
    const hero = try parseCards(2, .{ "As", "Kd" });
    const board = try parseCards(3, .{ "2s", "7h", "Tc" });
    const villain = Range.random();
    const ranges = [_]*const Range{&villain};
    const request = Request{
        .hero = hero,
        .board = &board,
        .opponent_ranges = &ranges,
        .simulations = 2_000,
        .seed = 9384729847,
        .exact_threshold = 0,
    };
    const first = try calculate(request);
    const second = try calculate(request);
    try std.testing.expectEqual(calculation.CalculationType.monte_carlo, first.calculation_type);
    try std.testing.expectEqual(first.wins, second.wins);
    try std.testing.expectEqual(first.losses, second.losses);
    try std.testing.expectEqual(first.ties, second.ties);
    try std.testing.expectEqual(first.equity, second.equity);
    try std.testing.expect(first.confidence_interval != null);
}
