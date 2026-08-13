const std = @import("std");
const cardlab = @import("cardlab-core");

const CliError = error{
    InvalidCommand,
    InvalidCardCount,
    TooManyCards,
};

const research = @import("research.zig");

pub fn main(init: std.process.Init) u8 {
    run(init) catch |err| {
        std.debug.print("cardlab: {s}\n\n", .{@errorName(err)});
        printUsage();
        return 2;
    };
    return 0;
}

fn run(init: std.process.Init) !void {
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, init.gpa);
    defer args.deinit();
    _ = args.next();
    const domain = args.next() orelse {
        printUsage();
        return;
    };
    if (std.mem.eql(u8, domain, "help") or std.mem.eql(u8, domain, "--help") or
        std.mem.eql(u8, domain, "-h"))
    {
        printUsage();
        return;
    }
    if (std.mem.eql(u8, domain, "version") or std.mem.eql(u8, domain, "--version") or std.mem.eql(u8, domain, "-V")) {
        std.debug.print("cardlab {s}\n", .{cardlab.version.string});
        return;
    }
    if (!std.mem.eql(u8, domain, "poker"))
        return research.dispatch(init.gpa, init.io, domain, args.next() orelse return error.InvalidCommand, &args);

    const command = args.next() orelse return error.InvalidCommand;
    if (!std.mem.eql(u8, command, "evaluate"))
        return research.dispatch(init.gpa, init.io, domain, command, &args);

    var json = false;
    var cards: [7]cardlab.Card = undefined;
    var card_count: usize = 0;
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--json")) {
            json = true;
            continue;
        }
        if (card_count == cards.len) return error.TooManyCards;
        cards[card_count] = try cardlab.Card.parse(arg);
        card_count += 1;
    }

    const best: cardlab.poker.evaluator.BestHand = switch (card_count) {
        5 => .{
            .value = try cardlab.poker.evaluator.evaluate5(cards[0..5].*),
            .cards = cards[0..5].*,
        },
        7 => try cardlab.poker.evaluator.evaluate7Best(cards),
        else => return error.InvalidCardCount,
    };
    const category_info = cardlab.poker.best_hands.info(best.category());

    if (json) {
        std.debug.print(
            "{{\"hand_value\":{d},\"category\":\"{s}\",\"best_five\":[",
            .{ best.value, category_info.name },
        );
        for (best.cards, 0..) |card, index| {
            const text = card.format();
            if (index > 0) std.debug.print(",", .{});
            std.debug.print("\"{s}\"", .{&text});
        }
        std.debug.print("]}}\n", .{});
        return;
    }

    std.debug.print("{s} (value {d})\nBest five:", .{ category_info.name, best.value });
    for (best.cards) |card| {
        const text = card.format();
        std.debug.print(" {s}", .{&text});
    }
    std.debug.print("\n{s}\nTie breaker: {s}\n", .{
        category_info.description,
        category_info.tie_breaker,
    });
}

fn printUsage() void {
    std.debug.print(
        \\CardLab - pure Zig card-game research engine
        \\
        \\Usage:
        \\  cardlab poker evaluate [--json] <5 or 7 cards>
        \\  cardlab poker range <notation> [dead cards...] [--json]
        \\  cardlab poker equity <hero1> <hero2> [options]
        \\  cardlab poker simulate [--hands=N] [--seed=N]
        \\  cardlab blackjack solve <player1> <player2> <dealer-up> [--h17|--s17]
        \\  cardlab blackjack strategy [--decks=N] [--h17|--s17]
        \\  cardlab blackjack simulate [--trials=N] [--seed=N] [--first=basic] [--second=random]
        \\  cardlab cfr kuhn [--iterations=N]
        \\  cardlab cfr leduc [--iterations=N] [--sampled] [--seed=N]
        \\  cardlab experiment run <file.toml>
        \\  cardlab --version
        \\
        \\Examples:
        \\  cardlab poker evaluate As Ks Qs Js Ts
        \\  cardlab poker evaluate --json Ah Ad Ac As Kd Qc 2h
        \\
    , .{});
}
