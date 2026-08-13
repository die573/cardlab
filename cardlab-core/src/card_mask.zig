const std = @import("std");
const Card = @import("card.zig").Card;

pub const CardMask = struct {
    bits: u64 = 0,

    pub const empty = CardMask{};
    pub const full = CardMask{ .bits = (@as(u64, 1) << 52) - 1 };

    pub fn fromCard(card: Card) CardMask {
        return .{ .bits = @as(u64, 1) << @intCast(card.value) };
    }

    pub fn fromCards(cards: []const Card) error{DuplicateCard}!CardMask {
        var result = empty;
        for (cards) |card| try result.insert(card);
        return result;
    }

    pub fn unionWith(a: CardMask, b: CardMask) CardMask {
        return .{ .bits = a.bits | b.bits };
    }

    pub fn intersection(a: CardMask, b: CardMask) CardMask {
        return .{ .bits = a.bits & b.bits };
    }

    pub fn without(a: CardMask, b: CardMask) CardMask {
        return .{ .bits = a.bits & ~b.bits };
    }

    pub fn contains(self: CardMask, card: Card) bool {
        return (self.bits & fromCard(card).bits) != 0;
    }

    pub fn insert(self: *CardMask, card: Card) error{DuplicateCard}!void {
        const bit = fromCard(card).bits;
        if ((self.bits & bit) != 0) return error.DuplicateCard;
        self.bits |= bit;
    }

    pub fn remove(self: *CardMask, card: Card) bool {
        const bit = fromCard(card).bits;
        const present = (self.bits & bit) != 0;
        self.bits &= ~bit;
        return present;
    }

    pub fn count(self: CardMask) u6 {
        return @intCast(@popCount(self.bits));
    }

    pub fn iterator(self: CardMask) Iterator {
        return .{ .remaining = self.bits };
    }

    pub const Iterator = struct {
        remaining: u64,

        pub fn next(self: *Iterator) ?Card {
            if (self.remaining == 0) return null;
            const index: u8 = @intCast(@ctz(self.remaining));
            self.remaining &= self.remaining - 1;
            return Card.fromIndexUnchecked(index);
        }
    };
};

test "card-mask set operations and iteration" {
    const ace_spades = try Card.parse("As");
    const king_hearts = try Card.parse("Kh");
    const two_clubs = try Card.parse("2c");

    const high = try CardMask.fromCards(&.{ ace_spades, king_hearts });
    const mixed = try CardMask.fromCards(&.{ king_hearts, two_clubs });
    try std.testing.expectEqual(@as(u6, 3), high.unionWith(mixed).count());
    try std.testing.expectEqual(@as(u6, 1), high.intersection(mixed).count());
    try std.testing.expect(high.intersection(mixed).contains(king_hearts));
    try std.testing.expectEqual(@as(u6, 1), high.without(mixed).count());

    var seen = CardMask.empty;
    var iter = high.unionWith(mixed).iterator();
    while (iter.next()) |card| try seen.insert(card);
    try std.testing.expectEqual(high.unionWith(mixed).bits, seen.bits);
    try std.testing.expectError(error.DuplicateCard, seen.insert(ace_spades));
}

test "full card mask contains exactly 52 cards" {
    try std.testing.expectEqual(@as(u6, 52), CardMask.full.count());
}
