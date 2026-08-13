const std = @import("std");
const Card = @import("card.zig").Card;
const CardMask = @import("card_mask.zig").CardMask;
const Rng = @import("rng.zig").Rng;

pub const Deck = struct {
    cards: [52]Card,
    cursor: u6,

    pub fn initOrdered() Deck {
        var deck: Deck = undefined;
        for (0..52) |index| deck.cards[index] = Card.fromIndexUnchecked(@intCast(index));
        deck.cursor = 0;
        return deck;
    }

    pub fn resetOrdered(self: *Deck) void {
        self.* = initOrdered();
    }

    pub fn shuffle(self: *Deck, rng: *Rng) void {
        var unshuffled: usize = self.cards.len;
        while (unshuffled > 1) {
            const other: usize = @intCast(rng.uniformBelow(@intCast(unshuffled)));
            unshuffled -= 1;
            std.mem.swap(Card, &self.cards[unshuffled], &self.cards[other]);
        }
        self.cursor = 0;
    }

    pub fn draw(self: *Deck) error{DeckExhausted}!Card {
        if (self.cursor >= 52) return error.DeckExhausted;
        const card = self.cards[self.cursor];
        self.cursor += 1;
        return card;
    }

    pub fn remaining(self: Deck) u6 {
        return 52 - self.cursor;
    }
};

test "ordered deck contains every card exactly once and exhausts" {
    var deck = Deck.initOrdered();
    var seen = CardMask.empty;
    for (0..52) |_| try seen.insert(try deck.draw());
    try std.testing.expectEqual(CardMask.full.bits, seen.bits);
    try std.testing.expectEqual(@as(u6, 0), deck.remaining());
    try std.testing.expectError(error.DeckExhausted, deck.draw());
}

test "shuffle is deterministic for the same seed" {
    var first = Deck.initOrdered();
    var second = Deck.initOrdered();
    var first_rng = Rng.init(12345);
    var second_rng = Rng.init(12345);
    first.shuffle(&first_rng);
    second.shuffle(&second_rng);

    for (first.cards, second.cards) |a, b| try std.testing.expectEqual(a.value, b.value);
}

test "shuffle retains all 52 unique cards" {
    var deck = Deck.initOrdered();
    var rng = Rng.init(88);
    deck.shuffle(&rng);
    var seen = CardMask.empty;
    for (0..52) |_| try seen.insert(try deck.draw());
    try std.testing.expectEqual(CardMask.full.bits, seen.bits);
}
