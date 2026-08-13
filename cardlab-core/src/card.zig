const std = @import("std");

pub const Rank = enum(u4) {
    two,
    three,
    four,
    five,
    six,
    seven,
    eight,
    nine,
    ten,
    jack,
    queen,
    king,
    ace,
};

pub const Suit = enum(u2) {
    clubs,
    diamonds,
    hearts,
    spades,
};

pub const ParseError = error{
    InvalidLength,
    InvalidRank,
    InvalidSuit,
};

/// Compact card representation. Valid cards have an index in 0...51, grouped
/// by suit, with ranks ordered from deuce through ace.
pub const Card = packed struct {
    value: u8,

    pub fn init(card_rank: Rank, card_suit: Suit) Card {
        return .{ .value = @as(u8, @intFromEnum(card_suit)) * 13 + @intFromEnum(card_rank) };
    }

    pub fn fromIndex(index: u8) error{InvalidCard}!Card {
        if (index >= 52) return error.InvalidCard;
        return .{ .value = index };
    }

    pub fn fromIndexUnchecked(index: u8) Card {
        std.debug.assert(index < 52);
        return .{ .value = index };
    }

    pub fn rank(self: Card) Rank {
        std.debug.assert(self.value < 52);
        return @enumFromInt(self.value % 13);
    }

    pub fn suit(self: Card) Suit {
        std.debug.assert(self.value < 52);
        return @enumFromInt(self.value / 13);
    }

    pub fn eql(a: Card, b: Card) bool {
        return a.value == b.value;
    }

    pub fn parse(text: []const u8) ParseError!Card {
        if (text.len != 2) return error.InvalidLength;

        const card_rank: Rank = switch (std.ascii.toUpper(text[0])) {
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
            else => return error.InvalidRank,
        };

        const card_suit: Suit = switch (std.ascii.toLower(text[1])) {
            'c' => .clubs,
            'd' => .diamonds,
            'h' => .hearts,
            's' => .spades,
            else => return error.InvalidSuit,
        };

        return init(card_rank, card_suit);
    }

    pub fn format(self: Card) [2]u8 {
        const ranks = "23456789TJQKA";
        const suits = "cdhs";
        return .{ ranks[@intFromEnum(self.rank())], suits[@intFromEnum(self.suit())] };
    }
};

test "all card indices round trip through text" {
    for (0..52) |index| {
        const original = Card.fromIndexUnchecked(@intCast(index));
        const text = original.format();
        const parsed = try Card.parse(&text);
        try std.testing.expectEqual(original.value, parsed.value);
    }
}

test "card parsing is strict and case insensitive" {
    const ace_spades = try Card.parse("aS");
    try std.testing.expectEqual(Rank.ace, ace_spades.rank());
    try std.testing.expectEqual(Suit.spades, ace_spades.suit());
    try std.testing.expectError(error.InvalidLength, Card.parse("10s"));
    try std.testing.expectError(error.InvalidRank, Card.parse("Xs"));
    try std.testing.expectError(error.InvalidSuit, Card.parse("Ax"));
    try std.testing.expectError(error.InvalidCard, Card.fromIndex(52));
}
