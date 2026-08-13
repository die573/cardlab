const std = @import("std");
const Card = @import("../card.zig").Card;
const CardMask = @import("../card_mask.zig").CardMask;

pub const Category = enum(u4) {
    high_card = 0,
    one_pair = 1,
    two_pair = 2,
    three_of_a_kind = 3,
    straight = 4,
    flush = 5,
    full_house = 6,
    four_of_a_kind = 7,
    straight_flush = 8,
};

/// Lexicographically packed value: category followed by up to five rank
/// tie-breakers. Numeric comparison is therefore poker-hand comparison.
pub const HandValue = u32;

pub const BestHand = struct {
    value: HandValue,
    cards: [5]Card,

    pub fn category(self: BestHand) Category {
        return categoryOf(self.value);
    }
};

pub const EvaluationError = error{DuplicateCard};

pub fn categoryOf(value: HandValue) Category {
    return @enumFromInt(@as(u4, @truncate(value >> 20)));
}

fn encode(category: Category, ranks: []const u4) HandValue {
    std.debug.assert(ranks.len <= 5);
    var value: HandValue = @as(HandValue, @intFromEnum(category)) << 20;
    for (ranks, 0..) |rank, index| {
        const shift: u5 = @intCast((4 - index) * 4);
        value |= @as(HandValue, rank) << shift;
    }
    return value;
}

fn straightHigh(rank_counts: [13]u8) ?u4 {
    var high: i8 = 12;
    while (high >= 4) : (high -= 1) {
        var complete = true;
        for (0..5) |offset| {
            const rank_index: usize = @intCast(high - @as(i8, @intCast(offset)));
            if (rank_counts[rank_index] == 0) {
                complete = false;
                break;
            }
        }
        if (complete) return @intCast(high);
    }

    // A-2-3-4-5: rank index 3 (five) is the high-card tie breaker.
    if (rank_counts[12] > 0 and rank_counts[0] > 0 and rank_counts[1] > 0 and
        rank_counts[2] > 0 and rank_counts[3] > 0)
    {
        return 3;
    }
    return null;
}

fn descendingRanks(rank_counts: [13]u8, output: *[5]u4) void {
    var out_index: usize = 0;
    var rank_index: i8 = 12;
    while (rank_index >= 0) : (rank_index -= 1) {
        var copies = rank_counts[@intCast(rank_index)];
        while (copies > 0) : (copies -= 1) {
            output[out_index] = @intCast(rank_index);
            out_index += 1;
        }
    }
    std.debug.assert(out_index == 5);
}

pub fn evaluate5(cards: [5]Card) EvaluationError!HandValue {
    _ = CardMask.fromCards(&cards) catch return error.DuplicateCard;

    var rank_counts = [_]u8{0} ** 13;
    var suit_counts = [_]u8{0} ** 4;
    for (cards) |card| {
        rank_counts[@intFromEnum(card.rank())] += 1;
        suit_counts[@intFromEnum(card.suit())] += 1;
    }

    var is_flush = false;
    for (suit_counts) |count| {
        if (count == 5) {
            is_flush = true;
            break;
        }
    }
    const straight_high = straightHigh(rank_counts);

    if (is_flush and straight_high != null)
        return encode(.straight_flush, &.{straight_high.?});

    var rank_index: i8 = 12;
    while (rank_index >= 0) : (rank_index -= 1) {
        if (rank_counts[@intCast(rank_index)] == 4) {
            var kicker: u4 = 0;
            for (0..13) |candidate| {
                if (rank_counts[candidate] == 1) kicker = @intCast(candidate);
            }
            return encode(.four_of_a_kind, &.{ @intCast(rank_index), kicker });
        }
    }

    var trip: ?u4 = null;
    var pair: ?u4 = null;
    rank_index = 12;
    while (rank_index >= 0) : (rank_index -= 1) {
        const count = rank_counts[@intCast(rank_index)];
        if (count == 3 and trip == null) trip = @intCast(rank_index);
        if (count == 2 and pair == null) pair = @intCast(rank_index);
    }
    if (trip != null and pair != null)
        return encode(.full_house, &.{ trip.?, pair.? });

    if (is_flush) {
        var ranks: [5]u4 = undefined;
        descendingRanks(rank_counts, &ranks);
        return encode(.flush, &ranks);
    }

    if (straight_high) |high| return encode(.straight, &.{high});

    if (trip) |trip_rank| {
        var kickers: [2]u4 = undefined;
        var kicker_index: usize = 0;
        rank_index = 12;
        while (rank_index >= 0) : (rank_index -= 1) {
            if (rank_counts[@intCast(rank_index)] == 1) {
                kickers[kicker_index] = @intCast(rank_index);
                kicker_index += 1;
            }
        }
        return encode(.three_of_a_kind, &.{ trip_rank, kickers[0], kickers[1] });
    }

    var pairs: [2]u4 = undefined;
    var pair_count: usize = 0;
    rank_index = 12;
    while (rank_index >= 0) : (rank_index -= 1) {
        if (rank_counts[@intCast(rank_index)] == 2) {
            pairs[pair_count] = @intCast(rank_index);
            pair_count += 1;
        }
    }
    if (pair_count == 2) {
        var kicker: u4 = 0;
        for (0..13) |candidate| {
            if (rank_counts[candidate] == 1) kicker = @intCast(candidate);
        }
        return encode(.two_pair, &.{ pairs[0], pairs[1], kicker });
    }

    if (pair_count == 1) {
        var kickers: [3]u4 = undefined;
        var kicker_index: usize = 0;
        rank_index = 12;
        while (rank_index >= 0) : (rank_index -= 1) {
            if (rank_counts[@intCast(rank_index)] == 1) {
                kickers[kicker_index] = @intCast(rank_index);
                kicker_index += 1;
            }
        }
        return encode(.one_pair, &.{ pairs[0], kickers[0], kickers[1], kickers[2] });
    }

    var ranks: [5]u4 = undefined;
    descendingRanks(rank_counts, &ranks);
    return encode(.high_card, &ranks);
}

/// Correctness-first seven-card evaluator. Every pair of excluded cards
/// identifies one of C(7, 5) = 21 five-card subsets.
pub fn evaluate7Best(cards: [7]Card) EvaluationError!BestHand {
    _ = CardMask.fromCards(&cards) catch return error.DuplicateCard;

    var best: ?BestHand = null;
    for (0..6) |first_excluded| {
        for (first_excluded + 1..7) |second_excluded| {
            var candidate: [5]Card = undefined;
            var candidate_index: usize = 0;
            for (cards, 0..) |card, index| {
                if (index == first_excluded or index == second_excluded) continue;
                candidate[candidate_index] = card;
                candidate_index += 1;
            }
            const value = try evaluate5(candidate);
            if (best == null or value > best.?.value)
                best = .{ .value = value, .cards = candidate };
        }
    }
    return best.?;
}

pub fn evaluate7(cards: [7]Card) EvaluationError!HandValue {
    return (try evaluate7Best(cards)).value;
}

fn parseCards(comptime count: usize, texts: [count][]const u8) ![count]Card {
    var cards: [count]Card = undefined;
    for (texts, 0..) |text, index| cards[index] = try Card.parse(text);
    return cards;
}

test "five-card category hierarchy is numerically sortable" {
    const examples = [_][5][]const u8{
        .{ "As", "Kd", "9h", "5c", "3d" },
        .{ "As", "Ad", "9h", "5c", "3d" },
        .{ "As", "Ad", "9h", "9c", "3d" },
        .{ "As", "Ad", "Ah", "5c", "3d" },
        .{ "9s", "8d", "7h", "6c", "5d" },
        .{ "As", "Js", "9s", "5s", "3s" },
        .{ "As", "Ad", "Ah", "9c", "9d" },
        .{ "As", "Ad", "Ah", "Ac", "3d" },
        .{ "9s", "8s", "7s", "6s", "5s" },
    };

    var previous: HandValue = 0;
    for (examples, 0..) |texts, index| {
        const value = try evaluate5(try parseCards(5, texts));
        if (index > 0) try std.testing.expect(value > previous);
        try std.testing.expectEqual(@as(u4, @intCast(index)), @intFromEnum(categoryOf(value)));
        previous = value;
    }
}

test "wheel is a five-high straight and loses to six-high" {
    const wheel = try evaluate5(try parseCards(5, .{ "As", "2d", "3h", "4c", "5s" }));
    const six_high = try evaluate5(try parseCards(5, .{ "2s", "3d", "4h", "5c", "6s" }));
    try std.testing.expectEqual(Category.straight, categoryOf(wheel));
    try std.testing.expect(six_high > wheel);
}

test "flush and full-house tie breakers compare correctly" {
    const ace_flush = try evaluate5(try parseCards(5, .{ "As", "Js", "9s", "5s", "3s" }));
    const king_flush = try evaluate5(try parseCards(5, .{ "Ks", "Qs", "9s", "5s", "3s" }));
    try std.testing.expect(ace_flush > king_flush);

    const aces_full = try evaluate5(try parseCards(5, .{ "As", "Ad", "Ah", "2c", "2d" }));
    const kings_full = try evaluate5(try parseCards(5, .{ "Ks", "Kd", "Kh", "Ac", "Ad" }));
    try std.testing.expect(aces_full > kings_full);
}

test "pair kickers and two-pair kicker are significant" {
    const pair_ace_kicker = try evaluate5(try parseCards(5, .{ "Qs", "Qd", "Ah", "5c", "3d" }));
    const pair_king_kicker = try evaluate5(try parseCards(5, .{ "Qh", "Qc", "Ks", "Jc", "Td" }));
    try std.testing.expect(pair_ace_kicker > pair_king_kicker);

    const two_pair_ace = try evaluate5(try parseCards(5, .{ "Ks", "Kd", "Qh", "Qc", "Ad" }));
    const two_pair_jack = try evaluate5(try parseCards(5, .{ "Kh", "Kc", "Qs", "Qd", "Jd" }));
    try std.testing.expect(two_pair_ace > two_pair_jack);
}

test "seven-card evaluator selects the best five of 21 subsets" {
    const cards = try parseCards(7, .{ "As", "Ks", "Qs", "Js", "Ts", "2d", "2c" });
    const best = try evaluate7Best(cards);
    try std.testing.expectEqual(Category.straight_flush, best.category());
    const used = try CardMask.fromCards(&best.cards);
    for ([_][]const u8{ "As", "Ks", "Qs", "Js", "Ts" }) |text|
        try std.testing.expect(used.contains(try Card.parse(text)));
}

test "evaluation rejects duplicate physical cards" {
    const duplicate = try parseCards(5, .{ "As", "As", "Qs", "Js", "Ts" });
    try std.testing.expectError(error.DuplicateCard, evaluate5(duplicate));
    const duplicate_seven = try parseCards(7, .{ "As", "As", "Qs", "Js", "Ts", "9d", "8c" });
    try std.testing.expectError(error.DuplicateCard, evaluate7(duplicate_seven));
}
