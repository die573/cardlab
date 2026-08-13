const std = @import("std");

pub const MAX_DECKS: u8 = 8;
pub const DealerSoft17 = enum { hit, stand };
pub const DoubleRule = enum { any_two, nine_to_eleven, ten_to_eleven };
pub const SurrenderRule = enum { none, early, late };

pub const Rational = struct {
    numerator: u16,
    denominator: u16,

    pub fn value(self: Rational) f64 {
        return @as(f64, @floatFromInt(self.numerator)) / @as(f64, @floatFromInt(self.denominator));
    }
};

pub const BlackjackRules = struct {
    decks: u8 = 6,
    dealer_soft_17: DealerSoft17 = .stand,
    blackjack_payout: Rational = .{ .numerator = 3, .denominator = 2 },
    double_rule: DoubleRule = .any_two,
    double_after_split: bool = true,
    maximum_splits: u8 = 3,
    resplit_aces: bool = false,
    hit_split_aces: bool = false,
    surrender: SurrenderRule = .late,
    dealer_peek: bool = true,
    shoe_penetration_percent: u8 = 75,

    pub fn validate(self: BlackjackRules) error{InvalidRules}!void {
        if (self.decks == 0 or self.decks > MAX_DECKS) return error.InvalidRules;
        if (self.blackjack_payout.denominator == 0 or self.blackjack_payout.numerator == 0) return error.InvalidRules;
        if (self.maximum_splits > 7) return error.InvalidRules;
        if (self.shoe_penetration_percent == 0 or self.shoe_penetration_percent > 100) return error.InvalidRules;
    }

    pub fn dealerHitsSoft17(self: BlackjackRules) bool {
        return self.dealer_soft_17 == .hit;
    }
};

test "rules validate configuration boundaries" {
    try (BlackjackRules{}).validate();
    var invalid = BlackjackRules{};
    invalid.decks = 0;
    try std.testing.expectError(error.InvalidRules, invalid.validate());
    invalid.decks = 9;
    try std.testing.expectError(error.InvalidRules, invalid.validate());
    invalid = BlackjackRules{};
    invalid.blackjack_payout.denominator = 0;
    try std.testing.expectError(error.InvalidRules, invalid.validate());
}
