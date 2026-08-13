const std = @import("std");
const Card = @import("card.zig").Card;
const CardMask = @import("card_mask.zig").CardMask;
const evaluator = @import("poker/evaluator.zig");
const range_mod = @import("poker/range.zig");
const equity = @import("poker/equity.zig");
const kuhn = @import("cfr/kuhn.zig");
const leduc = @import("cfr/leduc.zig");
const blackjack_rules = @import("blackjack/rules.zig");
const blackjack_solver = @import("blackjack/solver.zig");

pub const Kind = enum {
    evaluate5,
    evaluate7,
    range_filtering,
    heads_up_exact_equity,
    monte_carlo_equity,
    kuhn_cfr,
    leduc_cfr,
    blackjack_solver,
};

pub const Result = struct {
    kind: Kind,
    iterations: u64,
    work_units: u64,
    elapsed_ns: u64,
    checksum: u64,

    pub fn workPerSecond(self: Result) f64 {
        if (self.elapsed_ns == 0) return 0.0;
        return @as(f64, @floatFromInt(self.work_units)) * 1_000_000_000.0 /
            @as(f64, @floatFromInt(self.elapsed_ns));
    }
};

pub fn evaluate5(io: std.Io, iterations: u64) !Result {
    const cards = try parseCards(5, .{ "As", "Ks", "Qs", "Js", "Ts" });
    var checksum: u64 = 0xcbf29ce484222325;
    var timer = Timer.start(io);
    for (0..iterations) |_| checksum = mix(checksum, try evaluator.evaluate5(cards));
    return finish(.evaluate5, iterations, iterations, &timer, checksum);
}

pub fn evaluate7(io: std.Io, iterations: u64) !Result {
    const cards = try parseCards(7, .{ "As", "Ks", "Qs", "Js", "Ts", "2d", "2c" });
    var checksum: u64 = 0xcbf29ce484222325;
    var timer = Timer.start(io);
    for (0..iterations) |_| checksum = mix(checksum, try evaluator.evaluate7(cards));
    // The reference implementation evaluates 21 five-card subsets per call.
    return finish(.evaluate7, iterations, iterations * 21, &timer, checksum);
}

pub fn rangeFiltering(io: std.Io, iterations: u64) !Result {
    const source = range_mod.Range.random();
    var dead = CardMask.empty;
    try dead.insert(try Card.parse("As"));
    try dead.insert(try Card.parse("Kd"));
    var checksum: u64 = 0xcbf29ce484222325;
    var timer = Timer.start(io);
    for (0..iterations) |_| {
        const filtered = source.filtered(dead);
        checksum = mix(checksum, filtered.comboCount());
    }
    return finish(.range_filtering, iterations, iterations * range_mod.physical_combo_count, &timer, checksum);
}

pub fn headsUpExactEquity(io: std.Io, iterations: u64) !Result {
    const hero = try parseCards(2, .{ "As", "Ks" });
    const board = try parseCards(5, .{ "Qs", "Js", "Ts", "2d", "3c" });
    var villain = range_mod.Range.empty();
    try villain.set(try range_mod.Combo.init(try Card.parse("Ah"), try Card.parse("Ad")), 1.0);
    const ranges = [_]*const range_mod.Range{&villain};
    var checksum: u64 = 0xcbf29ce484222325;
    var samples: u64 = 0;
    var timer = Timer.start(io);
    for (0..iterations) |_| {
        const result = try equity.calculate(.{ .hero = hero, .board = &board, .opponent_ranges = &ranges });
        samples += result.samples;
        checksum = mix(checksum, @as(u64, @bitCast(result.equity)));
    }
    return finish(.heads_up_exact_equity, iterations, samples, &timer, checksum);
}

pub fn monteCarloEquity(io: std.Io, trials: u64, seed: u64) !Result {
    const hero = try parseCards(2, .{ "As", "Kd" });
    const board = try parseCards(3, .{ "2s", "7h", "Tc" });
    const villain = range_mod.Range.random();
    const ranges = [_]*const range_mod.Range{&villain};
    var timer = Timer.start(io);
    const result = try equity.calculate(.{
        .hero = hero,
        .board = &board,
        .opponent_ranges = &ranges,
        .simulations = trials,
        .seed = seed,
        .exact_threshold = 0,
    });
    var checksum: u64 = @bitCast(result.equity);
    checksum = mix(checksum, @as(u64, @intFromFloat(result.wins)));
    checksum = mix(checksum, @as(u64, @intFromFloat(result.losses)));
    return finish(.monte_carlo_equity, 1, result.samples, &timer, checksum);
}

pub fn kuhnCfr(io: std.Io, iterations: u64) !Result {
    var trainer = kuhn.Trainer{};
    var timer = Timer.start(io);
    const stats = trainer.train(iterations);
    var checksum: u64 = @bitCast(stats.mean_player_zero_utility);
    checksum = mix(checksum, stats.total_iterations);
    return finish(.kuhn_cfr, iterations, iterations, &timer, checksum);
}

pub fn leducCfr(io: std.Io, iterations: u64) !Result {
    var trainer = leduc.Trainer{};
    var timer = Timer.start(io);
    const stats = trainer.train(iterations);
    var checksum: u64 = @bitCast(stats.mean_player_zero_utility);
    checksum = mix(checksum, stats.information_sets);
    return finish(.leduc_cfr, iterations, stats.deals_traversed, &timer, checksum);
}

pub fn blackjackSolver(io: std.Io, allocator: std.mem.Allocator, iterations: u64) !Result {
    var solver = blackjack_solver.Solver.init(allocator, blackjack_rules.BlackjackRules{ .decks = 1 });
    defer solver.deinit();
    var shoe = blackjack_solver.ShoeCounts{};
    shoe.counts[@intFromEnum(blackjack_solver.RankCount.ten)] = 1;
    var checksum: u64 = 0xcbf29ce484222325;
    var timer = Timer.start(io);
    for (0..iterations) |_| {
        const values = try solver.evaluate(.{
            .player = blackjack_solver.SolverHand.two(.ten, .eight),
            .dealer_up = .six,
            .remaining = shoe,
        });
        checksum = mix(checksum, @as(u64, @bitCast(values.stand.?)));
    }
    return finish(.blackjack_solver, iterations, iterations, &timer, checksum);
}

const Timer = struct {
    io: std.Io,
    started: std.Io.Timestamp,

    fn start(io: std.Io) Timer {
        return .{ .io = io, .started = std.Io.Clock.awake.now(io) };
    }

    fn read(self: Timer) u64 {
        const elapsed = self.started.durationTo(std.Io.Clock.awake.now(self.io)).nanoseconds;
        return @intCast(@max(0, elapsed));
    }
};

fn finish(kind: Kind, iterations: u64, units: u64, timer: *Timer, checksum: u64) Result {
    return .{ .kind = kind, .iterations = iterations, .work_units = units, .elapsed_ns = timer.read(), .checksum = checksum };
}

fn mix(checksum: u64, value: anytype) u64 {
    return (checksum ^ @as(u64, @intCast(value))) *% 0x100000001b3;
}

fn parseCards(comptime count: usize, texts: [count][]const u8) ![count]Card {
    var cards: [count]Card = undefined;
    for (texts, 0..) |text, index| cards[index] = try Card.parse(text);
    return cards;
}

test "benchmark harness reports workloads and deterministic checksums" {
    const five = try evaluate5(std.testing.io, 10);
    const seven = try evaluate7(std.testing.io, 3);
    const ranges = try rangeFiltering(std.testing.io, 2);
    const exact = try headsUpExactEquity(std.testing.io, 2);
    const monte = try monteCarloEquity(std.testing.io, 50, 55);
    const kuhn_result = try kuhnCfr(std.testing.io, 10);
    const leduc_result = try leducCfr(std.testing.io, 2);
    const blackjack = try blackjackSolver(std.testing.io, std.testing.allocator, 2);
    try std.testing.expectEqual(@as(u64, 10), five.work_units);
    try std.testing.expectEqual(@as(u64, 63), seven.work_units);
    try std.testing.expectEqual(@as(u64, 2 * range_mod.physical_combo_count), ranges.work_units);
    try std.testing.expectEqual(@as(u64, 2), exact.work_units);
    try std.testing.expectEqual(@as(u64, 50), monte.work_units);
    try std.testing.expectEqual(@as(u64, 10), kuhn_result.work_units);
    try std.testing.expectEqual(@as(u64, 240), leduc_result.work_units);
    try std.testing.expectEqual(@as(u64, 2), blackjack.work_units);
    inline for (.{ five, seven, ranges, exact, monte, kuhn_result, leduc_result, blackjack }) |result| {
        try std.testing.expect(result.checksum != 0);
        try std.testing.expect(result.workPerSecond() >= 0.0);
    }
}

test "Monte Carlo benchmark checksum follows its seed" {
    const first = try monteCarloEquity(std.testing.io, 100, 999);
    const second = try monteCarloEquity(std.testing.io, 100, 999);
    try std.testing.expectEqual(first.checksum, second.checksum);
}
