const std = @import("std");
const cardlab = @import("cardlab-core");

pub fn dispatch(allocator: std.mem.Allocator, io: std.Io, domain: []const u8, command: []const u8, args: *std.process.Args.Iterator) !void {
    if (std.mem.eql(u8, domain, "poker")) {
        if (std.mem.eql(u8, command, "range")) return pokerRange(args);
        if (std.mem.eql(u8, command, "equity")) return pokerEquity(args);
        if (std.mem.eql(u8, command, "simulate")) return pokerSimulate(args);
    } else if (std.mem.eql(u8, domain, "blackjack") and std.mem.eql(u8, command, "solve")) {
        return blackjackSolve(allocator, args);
    } else if (std.mem.eql(u8, domain, "blackjack") and std.mem.eql(u8, command, "simulate")) {
        return @import("advanced.zig").blackjackSimulate(args);
    } else if (std.mem.eql(u8, domain, "blackjack") and std.mem.eql(u8, command, "strategy")) {
        return @import("advanced.zig").blackjackStrategy(allocator, args);
    } else if (std.mem.eql(u8, domain, "cfr") and std.mem.eql(u8, command, "kuhn")) {
        return cfrKuhn(args);
    } else if (std.mem.eql(u8, domain, "cfr") and std.mem.eql(u8, command, "leduc")) {
        return @import("advanced.zig").cfrLeduc(args);
    } else if (std.mem.eql(u8, domain, "experiment") and std.mem.eql(u8, command, "run")) {
        return @import("experiment_command.zig").run(allocator, io, args);
    }
    return error.InvalidCommand;
}

fn pokerRange(args: *std.process.Args.Iterator) !void {
    const notation = args.next() orelse return error.InvalidArguments;
    var poker_range = try cardlab.poker.range.Range.parse(notation);
    var dead = cardlab.CardMask.empty;
    var json = false;
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--json")) json = true else try dead.insert(try cardlab.Card.parse(arg));
    }
    poker_range = poker_range.filtered(dead);
    if (json) {
        std.debug.print("{{\"notation\":\"{s}\",\"physical_combinations\":{d},\"total_weight\":{d:.6}}}\n", .{
            notation, poker_range.comboCount(), poker_range.totalWeight(),
        });
    } else {
        std.debug.print("{s}: {d} unblocked physical combinations (weight {d:.3})\n", .{
            notation, poker_range.comboCount(), poker_range.totalWeight(),
        });
    }
}

fn pokerEquity(args: *std.process.Args.Iterator) !void {
    const hero = [2]cardlab.Card{
        try cardlab.Card.parse(args.next() orelse return error.InvalidArguments),
        try cardlab.Card.parse(args.next() orelse return error.InvalidArguments),
    };
    var board: [5]cardlab.Card = undefined;
    var board_count: usize = 0;
    var opponent_range = cardlab.poker.range.Range.random();
    var simulations: u64 = 100_000;
    var seed: u64 = 0;
    var threshold: u64 = 2_000_000;
    var json = false;
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--json")) {
            json = true;
        } else if (optionValue(arg, "--board=")) |value| {
            board_count = try parseCardList(value, &board);
        } else if (optionValue(arg, "--range=")) |value| {
            opponent_range = try cardlab.poker.range.Range.parse(value);
        } else if (optionValue(arg, "--simulations=")) |value| {
            simulations = try std.fmt.parseInt(u64, value, 10);
        } else if (optionValue(arg, "--seed=")) |value| {
            seed = try std.fmt.parseInt(u64, value, 10);
        } else if (optionValue(arg, "--exact-threshold=")) |value| {
            threshold = try std.fmt.parseInt(u64, value, 10);
        } else return error.InvalidArguments;
    }
    const ranges = [_]*const cardlab.poker.range.Range{&opponent_range};
    const result = try cardlab.poker.equity.calculate(.{
        .hero = hero,
        .board = board[0..board_count],
        .opponent_ranges = &ranges,
        .simulations = simulations,
        .seed = seed,
        .exact_threshold = threshold,
    });
    if (json) {
        std.debug.print(
            "{{\"calculation_type\":\"{s}\",\"wins\":{d:.6},\"losses\":{d:.6},\"ties\":{d:.6},\"equity\":{d:.8},\"samples\":{d}",
            .{ @tagName(result.calculation_type), result.wins, result.losses, result.ties, result.equity, result.samples },
        );
        if (result.standard_error) |standard_error|
            std.debug.print(",\"standard_error\":{d:.8}", .{standard_error});
        if (result.seed) |used_seed|
            std.debug.print(",\"rng\":\"{s}\",\"seed\":{d}", .{ result.rng_algorithm.?, used_seed });
        std.debug.print("}}\n", .{});
    } else {
        std.debug.print("{s}: equity {d:.4}% across {d} samples", .{
            @tagName(result.calculation_type), result.equity * 100.0, result.samples,
        });
        if (result.standard_error) |standard_error| std.debug.print(" (SE {d:.6})", .{standard_error});
        std.debug.print("\n", .{});
    }
}

fn pokerSimulate(args: *std.process.Args.Iterator) !void {
    var seed: u64 = 0;
    var hands: u64 = 1_000;
    while (args.next()) |arg| {
        if (optionValue(arg, "--seed=")) |value|
            seed = try std.fmt.parseInt(u64, value, 10)
        else if (optionValue(arg, "--hands=")) |value|
            hands = try std.fmt.parseInt(u64, value, 10)
        else
            return error.InvalidArguments;
    }
    var rng = cardlab.Rng.init(seed);
    var categories = [_]u64{0} ** 9;
    for (0..hands) |_| {
        var deck = cardlab.Deck.initOrdered();
        deck.shuffle(&rng);
        var seven: [7]cardlab.Card = undefined;
        for (&seven) |*card| card.* = try deck.draw();
        const value = try cardlab.poker.evaluator.evaluate7(seven);
        categories[@intFromEnum(cardlab.poker.evaluator.categoryOf(value))] += 1;
    }
    std.debug.print("seed={d} algorithm={s} hands={d}\n", .{ seed, cardlab.rng.algorithm, hands });
    for (categories, 0..) |count, index|
        std.debug.print("{s}: {d}\n", .{ @tagName(@as(cardlab.poker.evaluator.Category, @enumFromInt(index))), count });
}

fn blackjackSolve(allocator: std.mem.Allocator, args: *std.process.Args.Iterator) !void {
    const first = cardlab.blackjack.solver.countRank((try cardlab.Card.parse(args.next() orelse return error.InvalidArguments)).rank());
    const second = cardlab.blackjack.solver.countRank((try cardlab.Card.parse(args.next() orelse return error.InvalidArguments)).rank());
    const dealer = cardlab.blackjack.solver.countRank((try cardlab.Card.parse(args.next() orelse return error.InvalidArguments)).rank());
    var rules = cardlab.blackjack.BlackjackRules{};
    var json = false;
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--json")) json = true else if (std.mem.eql(u8, arg, "--h17")) rules.dealer_soft_17 = .hit else if (std.mem.eql(u8, arg, "--s17")) rules.dealer_soft_17 = .stand else return error.InvalidArguments;
    }
    var shoe = cardlab.blackjack.solver.ShoeCounts.full(rules.decks);
    try shoe.remove(first);
    try shoe.remove(second);
    try shoe.remove(dealer);
    var solver = cardlab.blackjack.Solver.init(allocator, rules);
    defer solver.deinit();
    const values = try solver.evaluate(.{
        .player = cardlab.blackjack.solver.SolverHand.two(first, second),
        .dealer_up = dealer,
        .remaining = shoe,
        .peeked_no_blackjack = rules.dealer_peek and (dealer == .ace or dealer == .ten),
    });
    const best = values.best().?;
    if (json) std.debug.print("{{\"best_action\":\"{s}\",\"best_ev\":{d:.8},\"gap\":{d:.8},\"evs\":{{", .{ @tagName(best.action), best.ev, best.gap }) else std.debug.print("Best: {s}, EV {d:.6}, gap {d:.6}\n", .{ @tagName(best.action), best.ev, best.gap });
    printBlackjackEvs(values);
    if (json) std.debug.print("}}}}\n", .{}) else std.debug.print("\n", .{});
}

fn cfrKuhn(args: *std.process.Args.Iterator) !void {
    var iterations: u64 = 100_000;
    while (args.next()) |arg| {
        if (optionValue(arg, "--iterations=")) |value| iterations = try std.fmt.parseInt(u64, value, 10) else return error.InvalidArguments;
    }
    var trainer = cardlab.cfr.kuhn.Trainer{};
    const stats = trainer.train(iterations);
    std.debug.print("Kuhn CFR: {d} iterations, player-0 utility {d:.8}\n", .{ stats.total_iterations, stats.mean_player_zero_utility });
    for (0..3) |card| {
        const strategy = trainer.averageStrategy(@intCast(card), .root);
        std.debug.print("card {d}: pass={d:.5} bet={d:.5}\n", .{ card + 1, strategy[0], strategy[1] });
    }
}

fn parseCardList(text: []const u8, output: *[5]cardlab.Card) !usize {
    var iterator = std.mem.tokenizeScalar(u8, text, ',');
    var count: usize = 0;
    while (iterator.next()) |card_text| {
        if (count == output.len) return error.TooManyCards;
        output[count] = try cardlab.Card.parse(card_text);
        count += 1;
    }
    return count;
}

fn optionValue(argument: []const u8, prefix: []const u8) ?[]const u8 {
    return if (std.mem.startsWith(u8, argument, prefix)) argument[prefix.len..] else null;
}

fn printBlackjackEvs(values: cardlab.blackjack.solver.ActionValues) void {
    var first = true;
    inline for (.{ cardlab.blackjack.solver.Action.stand, .hit, .double, .split, .surrender }) |action| {
        if (values.get(action)) |value| {
            if (!first) std.debug.print(",", .{});
            std.debug.print("\"{s}\":{d:.6}", .{ @tagName(action), value });
            first = false;
        }
    }
}
