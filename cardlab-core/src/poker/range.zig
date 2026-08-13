const std = @import("std");
const Card = @import("../card.zig").Card;
const Rank = @import("../card.zig").Rank;
const CardMask = @import("../card_mask.zig").CardMask;

pub const physical_combo_count = 1326;

pub const Combo = struct {
    first: Card,
    second: Card,

    pub fn init(a: Card, b: Card) error{DuplicateCard}!Combo {
        if (a.eql(b)) return error.DuplicateCard;
        return if (a.value < b.value)
            .{ .first = a, .second = b }
        else
            .{ .first = b, .second = a };
    }

    pub fn index(self: Combo) u11 {
        const low: u32 = self.first.value;
        const high: u32 = self.second.value;
        std.debug.assert(low < high);
        const base = (low * (103 - low)) / 2;
        return @intCast(base + high - low - 1);
    }

    pub fn fromIndex(combo_index: u11) Combo {
        std.debug.assert(combo_index < physical_combo_count);
        var remaining: u32 = combo_index;
        for (0..51) |low| {
            const row_length: u32 = @intCast(51 - low);
            if (remaining < row_length) {
                return .{
                    .first = Card.fromIndexUnchecked(@intCast(low)),
                    .second = Card.fromIndexUnchecked(@intCast(low + 1 + remaining)),
                };
            }
            remaining -= row_length;
        }
        unreachable;
    }

    pub fn mask(self: Combo) CardMask {
        return CardMask.fromCard(self.first).unionWith(CardMask.fromCard(self.second));
    }

    pub fn isSuited(self: Combo) bool {
        return self.first.suit() == self.second.suit();
    }

    pub fn isPair(self: Combo) bool {
        return self.first.rank() == self.second.rank();
    }

    pub fn blockedBy(self: Combo, dead: CardMask) bool {
        return (self.mask().bits & dead.bits) != 0;
    }
};

pub const WeightedCombo = struct {
    combo: Combo,
    weight: f64,
};

pub const Range = struct {
    weights: [physical_combo_count]f64 = [_]f64{0.0} ** physical_combo_count,

    pub fn empty() Range {
        return .{};
    }

    pub fn random() Range {
        return .{ .weights = [_]f64{1.0} ** physical_combo_count };
    }

    pub fn parse(text: []const u8) ParseError!Range {
        var result = empty();
        var tokens = std.mem.tokenizeAny(u8, text, " ,\t\r\n");
        var saw_token = false;
        while (tokens.next()) |token| {
            saw_token = true;
            try result.addNotation(token, 1.0);
        }
        if (!saw_token) return error.EmptyNotation;
        return result;
    }

    pub fn set(self: *Range, combo: Combo, combo_weight: f64) error{InvalidWeight}!void {
        if (!std.math.isFinite(combo_weight) or combo_weight < 0.0 or combo_weight > 1.0)
            return error.InvalidWeight;
        self.weights[combo.index()] = combo_weight;
    }

    pub fn weight(self: *const Range, combo: Combo) f64 {
        return self.weights[combo.index()];
    }

    pub fn comboCount(self: *const Range) u11 {
        var count: u11 = 0;
        for (self.weights) |combo_weight| {
            if (combo_weight > 0.0) count += 1;
        }
        return count;
    }

    pub fn totalWeight(self: *const Range) f64 {
        var total: f64 = 0.0;
        for (self.weights) |combo_weight| total += combo_weight;
        return total;
    }

    pub fn filtered(self: *const Range, dead: CardMask) Range {
        var result = self.*;
        for (&result.weights, 0..) |*combo_weight, index| {
            if (combo_weight.* > 0.0 and Combo.fromIndex(@intCast(index)).blockedBy(dead))
                combo_weight.* = 0.0;
        }
        return result;
    }

    pub fn iterator(self: *const Range) Iterator {
        return .{ .range = self };
    }

    pub const Iterator = struct {
        range: *const Range,
        next_index: usize = 0,

        pub fn next(self: *Iterator) ?WeightedCombo {
            while (self.next_index < physical_combo_count) {
                const index = self.next_index;
                self.next_index += 1;
                const combo_weight = self.range.weights[index];
                if (combo_weight > 0.0) {
                    return .{
                        .combo = Combo.fromIndex(@intCast(index)),
                        .weight = combo_weight,
                    };
                }
            }
            return null;
        }
    };

    pub fn addNotation(self: *Range, token: []const u8, combo_weight: f64) ParseError!void {
        if (!std.math.isFinite(combo_weight) or combo_weight < 0.0 or combo_weight > 1.0)
            return error.InvalidWeight;
        if (token.len < 2 or token.len > 5) return error.InvalidNotation;

        if (token.len == 5 and token[2] == '-') {
            const low_a = try parseRank(token[0]);
            const low_b = try parseRank(token[1]);
            const high_a = try parseRank(token[3]);
            const high_b = try parseRank(token[4]);
            if (low_a != low_b or high_a != high_b) return error.InvalidNotation;
            const low = @min(@intFromEnum(low_a), @intFromEnum(high_a));
            const high = @max(@intFromEnum(low_a), @intFromEnum(high_a));
            for (low..high + 1) |rank_value|
                try self.addClass(@enumFromInt(rank_value), @enumFromInt(rank_value), .both, combo_weight);
            return;
        }
        if (token.len == 5) return error.InvalidNotation;

        const first_rank = try parseRank(token[0]);
        const second_rank = try parseRank(token[1]);
        var suitedness: Suitedness = .both;
        var plus = false;
        for (token[2..]) |suffix| switch (std.ascii.toLower(suffix)) {
            's' => {
                if (suitedness != .both) return error.InvalidNotation;
                suitedness = .suited;
            },
            'o' => {
                if (suitedness != .both) return error.InvalidNotation;
                suitedness = .offsuit;
            },
            '+' => {
                if (plus) return error.InvalidNotation;
                plus = true;
            },
            else => return error.InvalidNotation,
        };

        if (first_rank == second_rank) {
            if (suitedness != .both) return error.InvalidNotation;
            const start = @intFromEnum(first_rank);
            const end: usize = if (plus) 13 else start + 1;
            for (start..end) |rank_value|
                try self.addClass(@enumFromInt(rank_value), @enumFromInt(rank_value), .both, combo_weight);
            return;
        }

        try self.addClass(first_rank, second_rank, suitedness, combo_weight);
        if (plus) {
            const first_value = @intFromEnum(first_rank);
            const second_value = @intFromEnum(second_rank);
            if (second_value >= first_value) return error.InvalidNotation;
            for (second_value + 1..first_value) |rank_value|
                try self.addClass(first_rank, @enumFromInt(rank_value), suitedness, combo_weight);
        }
    }

    fn addClass(
        self: *Range,
        first_rank: Rank,
        second_rank: Rank,
        suitedness: Suitedness,
        combo_weight: f64,
    ) !void {
        if (first_rank == second_rank) {
            for (0..4) |first_suit| {
                for (first_suit + 1..4) |second_suit| {
                    try self.set(try Combo.init(
                        Card.init(first_rank, @enumFromInt(first_suit)),
                        Card.init(second_rank, @enumFromInt(second_suit)),
                    ), combo_weight);
                }
            }
            return;
        }

        for (0..4) |first_suit| {
            for (0..4) |second_suit| {
                const same_suit = first_suit == second_suit;
                if (suitedness == .suited and !same_suit) continue;
                if (suitedness == .offsuit and same_suit) continue;
                try self.set(try Combo.init(
                    Card.init(first_rank, @enumFromInt(first_suit)),
                    Card.init(second_rank, @enumFromInt(second_suit)),
                ), combo_weight);
            }
        }
    }
};

const Suitedness = enum { both, suited, offsuit };

pub const ParseError = error{
    EmptyNotation,
    InvalidNotation,
    InvalidRank,
    InvalidWeight,
    DuplicateCard,
};

fn parseRank(byte: u8) error{InvalidRank}!Rank {
    return switch (std.ascii.toUpper(byte)) {
        '2' => .two,
        '3' => .three,
        '4' => .four,
        '5' => .five,
        '6' => .six,
        '7' => .seven,
        '8' => .eight,
        '9' => .nine,
        'T' => .ten,
        'J' => .jack,
        'Q' => .queen,
        'K' => .king,
        'A' => .ace,
        else => error.InvalidRank,
    };
}

test "all 1326 physical combos have stable round-trip indices" {
    var seen = [_]bool{false} ** physical_combo_count;
    for (0..physical_combo_count) |index| {
        const combo = Combo.fromIndex(@intCast(index));
        try std.testing.expect(combo.first.value < combo.second.value);
        try std.testing.expectEqual(@as(u11, @intCast(index)), combo.index());
        try std.testing.expect(!seen[combo.index()]);
        seen[combo.index()] = true;
    }
}

test "common range notation expands to physical combinations" {
    var aces = try Range.parse("AA");
    try std.testing.expectEqual(@as(u11, 6), aces.comboCount());
    try std.testing.expectEqual(@as(u11, 78), (try Range.parse("22+")).comboCount());
    try std.testing.expectEqual(@as(u11, 18), (try Range.parse("QQ+")).comboCount());
    try std.testing.expectEqual(@as(u11, 16), (try Range.parse("AK")).comboCount());
    try std.testing.expectEqual(@as(u11, 4), (try Range.parse("AKs")).comboCount());
    try std.testing.expectEqual(@as(u11, 12), (try Range.parse("AKo")).comboCount());
    try std.testing.expectEqual(@as(u11, 8), (try Range.parse("AQs+")).comboCount());
    try std.testing.expectEqual(@as(u11, 48), (try Range.parse("22-99")).comboCount());

    aces = aces.filtered(CardMask.fromCard(try Card.parse("As")));
    try std.testing.expectEqual(@as(u11, 3), aces.comboCount());
}

test "range weights and blockers retain physical combo identity" {
    var poker_range = Range.empty();
    const combo = try Combo.init(try Card.parse("As"), try Card.parse("Kh"));
    try poker_range.set(combo, 0.35);
    try std.testing.expectApproxEqAbs(@as(f64, 0.35), poker_range.weight(combo), 0.000001);
    try std.testing.expectEqual(@as(u11, 1), poker_range.comboCount());
    const blocked = poker_range.filtered(CardMask.fromCard(try Card.parse("As")));
    try std.testing.expectEqual(@as(u11, 0), blocked.comboCount());
    try std.testing.expectError(error.InvalidWeight, poker_range.set(combo, 1.1));
}
