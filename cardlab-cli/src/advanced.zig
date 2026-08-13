const std = @import("std");
const cardlab = @import("cardlab-core");

pub fn cfrLeduc(args: *std.process.Args.Iterator) !void {
    var iterations: u64 = 1_000;
    var seed: u64 = 0;
    var sampled = false;
    while (args.next()) |arg| {
        if (optionValue(arg, "--iterations=")) |value|
            iterations = try std.fmt.parseInt(u64, value, 10)
        else if (optionValue(arg, "--seed=")) |value|
            seed = try std.fmt.parseInt(u64, value, 10)
        else if (std.mem.eql(u8, arg, "--sampled"))
            sampled = true
        else
            return error.InvalidArguments;
    }
    var trainer = cardlab.cfr.leduc.Trainer{};
    const stats = if (sampled) blk: {
        var rng = cardlab.Rng.init(seed);
        break :blk trainer.trainSampled(iterations, &rng);
    } else trainer.train(iterations);
    std.debug.print("Leduc CFR ({s} six-card abstraction): iterations={d} deals={d} infosets={d} utility={d:.8}\n", .{
        if (sampled) "chance-sampled" else "enumerated",
        stats.total_iterations,
        stats.deals_traversed,
        stats.information_sets,
        stats.mean_player_zero_utility,
    });
}

pub fn blackjackSimulate(args: *std.process.Args.Iterator) !void {
    var trials: u64 = 10_000;
    var seed: u64 = 0;
    var first: cardlab.simulation.blackjack.Policy = .basic;
    var second: cardlab.simulation.blackjack.Policy = .random;
    while (args.next()) |arg| {
        if (optionValue(arg, "--trials=")) |value|
            trials = try std.fmt.parseInt(u64, value, 10)
        else if (optionValue(arg, "--seed=")) |value|
            seed = try std.fmt.parseInt(u64, value, 10)
        else if (optionValue(arg, "--first=")) |value|
            first = parsePolicy(value) orelse return error.InvalidArguments
        else if (optionValue(arg, "--second=")) |value|
            second = parsePolicy(value) orelse return error.InvalidArguments
        else
            return error.InvalidArguments;
    }
    const result = try cardlab.simulation.blackjack.comparePolicies(.{
        .first = first,
        .second = second,
        .trials = trials,
        .seed = seed,
    });
    printSimulation(@tagName(first), result.first);
    printSimulation(@tagName(second), result.second);
}

pub fn blackjackStrategy(allocator: std.mem.Allocator, args: *std.process.Args.Iterator) !void {
    var rules = cardlab.blackjack.BlackjackRules{};
    while (args.next()) |arg| {
        if (optionValue(arg, "--decks=")) |value|
            rules.decks = try std.fmt.parseInt(u8, value, 10)
        else if (std.mem.eql(u8, arg, "--h17"))
            rules.dealer_soft_17 = .hit
        else if (std.mem.eql(u8, arg, "--s17"))
            rules.dealer_soft_17 = .stand
        else
            return error.InvalidArguments;
    }
    var generator = cardlab.blackjack.StrategyGenerator.init(allocator, rules);
    defer generator.deinit();
    const table = try generator.generateFreshShoe();
    std.debug.print("Generated from exact shoe composition: {d} decks, dealer {s} soft 17\n", .{
        rules.decks,
        if (rules.dealerHitsSoft17()) "hits" else "stands",
    });
    std.debug.print("Hard totals (dealer A,2..10):\n", .{});
    for (table.hard, 0..) |row, index| printStrategyRow(index + 5, row);
    std.debug.print("Soft hands A2..A9:\n", .{});
    for (table.soft, 0..) |row, index| printStrategyRow(index + 2, row);
    std.debug.print("Pairs AA..TT:\n", .{});
    for (table.pairs, 0..) |row, index| printStrategyRow(index + 1, row);
}

fn printStrategyRow(label: usize, row: anytype) void {
    std.debug.print("{d:>2}:", .{label});
    for (row) |cell| std.debug.print(" {s}", .{shortAction(cell.best_action)});
    std.debug.print("\n", .{});
}

fn shortAction(action: cardlab.blackjack.solver.Action) []const u8 {
    return switch (action) {
        .stand => "S",
        .hit => "H",
        .double => "D",
        .split => "P",
        .surrender => "R",
    };
}

fn printSimulation(name: []const u8, result: cardlab.simulation.blackjack.Result) void {
    const interval = result.confidence95();
    std.debug.print("{s}: trials={d} EV={d:.6} variance={d:.6} SE={d:.6} CI95=[{d:.6},{d:.6}] seed={d}\n", .{
        name, result.trials(), result.ev(), result.variance(), result.standardError(), interval.low, interval.high, result.seed,
    });
}

fn parsePolicy(value: []const u8) ?cardlab.simulation.blackjack.Policy {
    inline for (@typeInfo(cardlab.simulation.blackjack.Policy).@"enum".fields) |field|
        if (std.mem.eql(u8, value, field.name)) return @enumFromInt(field.value);
    return null;
}

fn optionValue(argument: []const u8, prefix: []const u8) ?[]const u8 {
    return if (std.mem.startsWith(u8, argument, prefix)) argument[prefix.len..] else null;
}
