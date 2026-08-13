const std = @import("std");
const card_mod = @import("../card.zig");
const Card = card_mod.Card;

pub const MAX_CARDS: usize = 22;
pub const Status = enum { active, standing, busted, surrendered };

pub const Value = struct {
    hard_total: u8,
    total: u8,
    soft: bool,
    bust: bool,
};

pub const Hand = struct {
    cards: [MAX_CARDS]Card = undefined,
    count: u8 = 0,
    wager: i64 = 0,
    status: Status = .active,
    from_split: bool = false,
    split_aces: bool = false,
    doubled: bool = false,

    pub fn add(self: *Hand, card: Card) error{HandFull}!void {
        if (self.count >= MAX_CARDS) return error.HandFull;
        self.cards[self.count] = card;
        self.count += 1;
        if (self.value().bust) self.status = .busted;
    }

    pub fn value(self: Hand) Value {
        var hard: u8 = 0;
        var aces: u8 = 0;
        for (self.cards[0..self.count]) |card| switch (card.rank()) {
            .ace => {
                hard += 1;
                aces += 1;
            },
            .ten, .jack, .queen, .king => hard += 10,
            else => hard += @as(u8, @intFromEnum(card.rank())) + 2,
        };
        const soft = aces > 0 and hard <= 11;
        const total = hard + if (soft) @as(u8, 10) else 0;
        return .{ .hard_total = hard, .total = total, .soft = soft, .bust = total > 21 };
    }

    pub fn isBlackjack(self: Hand) bool {
        return self.count == 2 and !self.from_split and self.value().total == 21;
    }

    pub fn canSplit(self: Hand) bool {
        return self.count == 2 and self.cards[0].rank() == self.cards[1].rank();
    }

    pub fn isPairOfAces(self: Hand) bool {
        return self.canSplit() and self.cards[0].rank() == .ace;
    }
};

fn c(text: []const u8) !Card {
    return Card.parse(text);
}

test "multiple aces choose the highest non-busting total" {
    var h = Hand{};
    try h.add(try c("As"));
    try h.add(try c("Ah"));
    try h.add(try c("9c"));
    try std.testing.expectEqual(@as(u8, 21), h.value().total);
    try std.testing.expect(h.value().soft);
    try h.add(try c("Ad"));
    try std.testing.expectEqual(@as(u8, 12), h.value().total);
    try std.testing.expect(!h.value().soft);
}

test "blackjack excludes split hands and bust is tracked" {
    var h = Hand{};
    try h.add(try c("As"));
    try h.add(try c("Kh"));
    try std.testing.expect(h.isBlackjack());
    h.from_split = true;
    try std.testing.expect(!h.isBlackjack());
    try h.add(try c("Qc"));
    try h.add(try c("Qd"));
    try std.testing.expect(h.value().bust);
    try std.testing.expectEqual(Status.busted, h.status);
}

test "split requires identical physical ranks" {
    var pair = Hand{};
    try pair.add(try c("Ts"));
    try pair.add(try c("Th"));
    try std.testing.expect(pair.canSplit());
    var unlike = Hand{};
    try unlike.add(try c("Ts"));
    try unlike.add(try c("Kh"));
    try std.testing.expect(!unlike.canSplit());
}
