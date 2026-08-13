const std = @import("std");
const cardlab = @import("cardlab-core");

pub fn run(allocator: std.mem.Allocator, io: std.Io, args: *std.process.Args.Iterator) !void {
    const path = args.next() orelse return error.InvalidArguments;
    const source = try std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(1024 * 1024));
    defer allocator.free(source);
    const experiment = try cardlab.experiment.parse(source);
    switch (experiment.data) {
        .blackjack_action => |data| {
            const result = try cardlab.simulation.blackjack.compareAction(.{
                .rules = data.rules,
                .action = @enumFromInt(@intFromEnum(data.action)),
                .continuation = @enumFromInt(@intFromEnum(data.continuation_policy)),
                .trials = experiment.trials,
                .seed = experiment.seed,
            });
            printSimulation(experiment.name, result);
        },
        .blackjack_rules => |data| {
            const result = try cardlab.simulation.blackjack.compareRules(.{
                .first = data.first,
                .second = data.second,
                .policy = @enumFromInt(@intFromEnum(data.policy)),
                .trials = experiment.trials,
                .seed = experiment.seed,
            });
            printSimulation("first", result.first);
            printSimulation("second", result.second);
        },
        .poker_equity => |data| try runPokerEquity(experiment.name, experiment.seed, experiment.trials, data),
    }
}

fn runPokerEquity(name: []const u8, seed: u64, trials: u64, data: cardlab.experiment.PokerEquity) !void {
    if (data.opponents != 1) return error.UnsupportedOpponentCount;
    var hero_tokens = std.mem.tokenizeAny(u8, data.hero, " ,");
    const hero = [2]cardlab.Card{
        try cardlab.Card.parse(hero_tokens.next() orelse return error.InvalidArguments),
        try cardlab.Card.parse(hero_tokens.next() orelse return error.InvalidArguments),
    };
    if (hero_tokens.next() != null) return error.InvalidArguments;
    var board: [5]cardlab.Card = undefined;
    var board_count: usize = 0;
    var board_tokens = std.mem.tokenizeAny(u8, data.board, " ,");
    while (board_tokens.next()) |text| {
        if (board_count == board.len) return error.InvalidArguments;
        board[board_count] = try cardlab.Card.parse(text);
        board_count += 1;
    }
    const opponent_range = if (std.mem.eql(u8, data.opponent_range, "random"))
        cardlab.poker.range.Range.random()
    else
        try cardlab.poker.range.Range.parse(data.opponent_range);
    const ranges = [_]*const cardlab.poker.range.Range{&opponent_range};
    const result = try cardlab.poker.equity.calculate(.{
        .hero = hero,
        .board = board[0..board_count],
        .opponent_ranges = &ranges,
        .simulations = trials,
        .seed = seed,
        .exact_threshold = data.exact_threshold,
    });
    std.debug.print("{s}: type={s} samples={d} equity={d:.8} wins={d:.3} losses={d:.3} ties={d:.3} seed={d}\n", .{
        name, @tagName(result.calculation_type), result.samples, result.equity, result.wins, result.losses, result.ties, seed,
    });
}

fn printSimulation(name: []const u8, result: cardlab.simulation.blackjack.Result) void {
    const interval = result.confidence95();
    std.debug.print("{s}: trials={d} EV={d:.8} variance={d:.8} SE={d:.8} CI95=[{d:.8},{d:.8}] seed={d} rng={s}\n", .{
        name, result.trials(), result.ev(), result.variance(), result.standardError(), interval.low, interval.high, result.seed, result.algorithm,
    });
}
