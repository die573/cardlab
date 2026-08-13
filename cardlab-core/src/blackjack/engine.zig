const std = @import("std");
const card_mod = @import("../card.zig");
const Card = card_mod.Card;
const Rank = card_mod.Rank;
const Rng = @import("../rng.zig").Rng;
const rules_mod = @import("rules.zig");
const BlackjackRules = rules_mod.BlackjackRules;
const Hand = @import("hand.zig").Hand;

pub const MAX_SHOE_CARDS: usize = 52 * @as(usize, rules_mod.MAX_DECKS);
pub const MAX_HANDS: usize = 8;
pub const MAX_EVENTS: usize = 128;

pub const Shoe = struct {
    cards: [MAX_SHOE_CARDS]Card = undefined,
    count: u16 = 0,
    cursor: u16 = 0,
    cut_card: u16 = 0,

    pub fn init(rules: BlackjackRules, rng: *Rng) !Shoe {
        try rules.validate();
        var self = Shoe{};
        for (0..rules.decks) |_| for (0..52) |index| {
            self.cards[self.count] = Card.fromIndexUnchecked(@intCast(index));
            self.count += 1;
        };
        var n: usize = self.count;
        while (n > 1) {
            const other: usize = @intCast(rng.uniformBelow(@intCast(n)));
            n -= 1;
            std.mem.swap(Card, &self.cards[n], &self.cards[other]);
        }
        self.cut_card = @intCast((@as(u32, self.count) * rules.shoe_penetration_percent) / 100);
        return self;
    }

    /// Test/scenario constructor. Cards are drawn in slice order.
    pub fn stacked(source_cards: []const Card) error{TooManyCards}!Shoe {
        if (source_cards.len > MAX_SHOE_CARDS) return error.TooManyCards;
        var self = Shoe{};
        self.count = @intCast(source_cards.len);
        self.cut_card = self.count;
        @memcpy(self.cards[0..source_cards.len], source_cards);
        return self;
    }

    pub fn draw(self: *Shoe) error{ShoeExhausted}!Card {
        if (self.cursor >= self.count) return error.ShoeExhausted;
        const result = self.cards[self.cursor];
        self.cursor += 1;
        return result;
    }

    pub fn needsShuffle(self: Shoe) bool {
        return self.cursor >= self.cut_card;
    }
    pub fn remaining(self: Shoe) u16 {
        return self.count - self.cursor;
    }
};

pub const Action = enum { hit, stand, double, split, surrender };
pub const LegalActions = struct {
    hit: bool = false,
    stand: bool = false,
    double: bool = false,
    split: bool = false,
    surrender: bool = false,

    pub fn contains(self: LegalActions, action: Action) bool {
        return switch (action) {
            .hit => self.hit,
            .stand => self.stand,
            .double => self.double,
            .split => self.split,
            .surrender => self.surrender,
        };
    }
};

pub const Phase = enum { player_turn, dealer_turn, settled };
pub const EventKind = enum { round_started, card_dealt, player_hit, player_stood, player_doubled, player_split, player_surrendered, dealer_revealed, dealer_hit, hand_settled, round_settled };
pub const Event = struct {
    sequence: u16,
    kind: EventKind,
    hand_index: ?u8 = null,
    card: ?Card = null,
    amount: i64 = 0,
};

pub const RoundError = error{ InvalidRules, InvalidWager, InsufficientFunds, IllegalAction, ShoeExhausted, HandFull, TooManyHands, EventOverflow };

pub const Round = struct {
    rules: BlackjackRules,
    shoe: Shoe,
    player_hands: [MAX_HANDS]Hand = [_]Hand{.{}} ** MAX_HANDS,
    hand_count: u8 = 1,
    current_hand: u8 = 0,
    dealer: Hand = .{},
    dealer_hole_revealed: bool = false,
    phase: Phase = .player_turn,
    split_count: u8 = 0,
    initial_balance: i64,
    balance: i64,
    events: [MAX_EVENTS]Event = undefined,
    event_count: u16 = 0,

    pub fn init(rules: BlackjackRules, shoe: Shoe, balance: i64, wager: i64) RoundError!Round {
        rules.validate() catch return error.InvalidRules;
        if (wager <= 0 or @rem(wager, 2) != 0 or @rem(wager, rules.blackjack_payout.denominator) != 0) return error.InvalidWager;
        if (balance < wager) return error.InsufficientFunds;
        var self = Round{ .rules = rules, .shoe = shoe, .initial_balance = balance, .balance = balance - wager };
        self.player_hands[0].wager = wager;
        try self.emit(.round_started, null, null, wager);
        try self.dealToPlayer(0);
        try self.dealToDealer(false);
        try self.dealToPlayer(0);
        try self.dealToDealer(true);

        if (rules.dealer_peek and dealerCanPeek(self.dealer.cards[0].rank()) and self.dealer.isBlackjack()) {
            if (rules.surrender != .early) try self.finishDealerNatural();
        } else if (self.player_hands[0].isBlackjack()) {
            try self.finishDealerNatural();
        }
        return self;
    }

    fn emit(self: *Round, kind: EventKind, hand_index: ?u8, card: ?Card, amount: i64) RoundError!void {
        if (self.event_count >= MAX_EVENTS) return error.EventOverflow;
        self.events[self.event_count] = .{ .sequence = self.event_count, .kind = kind, .hand_index = hand_index, .card = card, .amount = amount };
        self.event_count += 1;
    }

    fn dealToPlayer(self: *Round, index: u8) RoundError!void {
        const card = self.shoe.draw() catch return error.ShoeExhausted;
        self.player_hands[index].add(card) catch return error.HandFull;
        try self.emit(.card_dealt, index, card, 0);
    }

    fn dealToDealer(self: *Round, hidden: bool) RoundError!void {
        const card = self.shoe.draw() catch return error.ShoeExhausted;
        self.dealer.add(card) catch return error.HandFull;
        try self.emit(.card_dealt, null, if (hidden) null else card, 0);
    }

    pub fn legalActions(self: Round) LegalActions {
        if (self.phase != .player_turn or self.current_hand >= self.hand_count) return .{};
        const h = self.player_hands[self.current_hand];
        if (h.status != .active) return .{};
        if (self.rules.surrender == .early and self.rules.dealer_peek and self.dealer.isBlackjack()) {
            return .{ .stand = true, .surrender = !h.from_split and h.count == 2 };
        }
        const split_ace_locked = h.split_aces and !self.rules.hit_split_aces;
        return .{
            .hit = !split_ace_locked,
            .stand = true,
            .double = !split_ace_locked and self.canDouble(h),
            .split = self.canSplit(h),
            .surrender = self.canSurrender(h),
        };
    }

    fn canDouble(self: Round, h: Hand) bool {
        if (h.count != 2 or self.balance < h.wager) return false;
        if (h.from_split and !self.rules.double_after_split) return false;
        const total = h.value().total;
        return switch (self.rules.double_rule) {
            .any_two => true,
            .nine_to_eleven => total >= 9 and total <= 11,
            .ten_to_eleven => total >= 10 and total <= 11,
        };
    }

    fn canSplit(self: Round, h: Hand) bool {
        if (!h.canSplit() or self.balance < h.wager or self.split_count >= self.rules.maximum_splits or self.hand_count >= MAX_HANDS) return false;
        if (h.split_aces and !self.rules.resplit_aces) return false;
        return true;
    }

    fn canSurrender(self: Round, h: Hand) bool {
        if (h.from_split or h.count != 2 or self.current_hand != 0 or self.hand_count != 1) return false;
        return switch (self.rules.surrender) {
            .none => false,
            .early => true,
            .late => !self.rules.dealer_peek or !dealerCanPeek(self.dealer.cards[0].rank()) or !self.dealer.isBlackjack(),
        };
    }

    pub fn apply(self: *Round, action: Action) RoundError!void {
        const before = self.*;
        self.applyInner(action) catch |err| {
            self.* = before;
            return err;
        };
    }

    fn applyInner(self: *Round, action: Action) RoundError!void {
        if (!self.legalActions().contains(action)) return error.IllegalAction;
        if (self.rules.surrender == .early and self.rules.dealer_peek and self.dealer.isBlackjack() and action != .surrender) {
            return self.finishDealerNatural();
        }
        const index = self.current_hand;
        switch (action) {
            .hit => {
                try self.emit(.player_hit, index, null, 0);
                try self.dealToPlayer(index);
                if (self.player_hands[index].status == .busted or self.player_hands[index].value().total == 21) try self.advancePlayer();
            },
            .stand => {
                self.player_hands[index].status = .standing;
                try self.emit(.player_stood, index, null, 0);
                try self.advancePlayer();
            },
            .double => {
                const wager = self.player_hands[index].wager;
                self.balance -= wager;
                self.player_hands[index].wager += wager;
                self.player_hands[index].doubled = true;
                try self.emit(.player_doubled, index, null, wager);
                try self.dealToPlayer(index);
                if (self.player_hands[index].status == .active) self.player_hands[index].status = .standing;
                try self.advancePlayer();
            },
            .split => try self.splitCurrent(),
            .surrender => {
                self.player_hands[index].status = .surrendered;
                try self.emit(.player_surrendered, index, null, 0);
                try self.advancePlayer();
            },
        }
    }

    fn splitCurrent(self: *Round) RoundError!void {
        const index = self.current_hand;
        const old = self.player_hands[index];
        if (self.hand_count >= MAX_HANDS) return error.TooManyHands;
        var move: usize = self.hand_count;
        while (move > index + 1) : (move -= 1) self.player_hands[move] = self.player_hands[move - 1];
        const aces = old.cards[0].rank() == .ace;
        var left = Hand{ .wager = old.wager, .from_split = true, .split_aces = aces };
        var right = Hand{ .wager = old.wager, .from_split = true, .split_aces = aces };
        left.add(old.cards[0]) catch unreachable;
        right.add(old.cards[1]) catch unreachable;
        self.player_hands[index] = left;
        self.player_hands[index + 1] = right;
        self.hand_count += 1;
        self.split_count += 1;
        self.balance -= old.wager;
        try self.emit(.player_split, index, null, old.wager);
        try self.dealToPlayer(index);
        try self.dealToPlayer(index + 1);
        if (self.player_hands[index].value().total == 21 and !(aces and self.player_hands[index].canSplit() and self.rules.resplit_aces)) {
            self.player_hands[index].status = .standing;
            try self.advancePlayer();
        }
    }

    fn advancePlayer(self: *Round) RoundError!void {
        var next: usize = self.current_hand + 1;
        while (next < self.hand_count and self.player_hands[next].status != .active) : (next += 1) {}
        if (next < self.hand_count) {
            self.current_hand = @intCast(next);
            return;
        }
        try self.runDealerAndSettle();
    }

    fn finishDealerNatural(self: *Round) RoundError!void {
        self.dealer_hole_revealed = true;
        try self.emit(.dealer_revealed, null, self.dealer.cards[1], 0);
        try self.settle();
    }

    fn runDealerAndSettle(self: *Round) RoundError!void {
        self.phase = .dealer_turn;
        self.dealer_hole_revealed = true;
        try self.emit(.dealer_revealed, null, self.dealer.cards[1], 0);
        var any_live = false;
        for (self.player_hands[0..self.hand_count]) |h| if (h.status != .busted and h.status != .surrendered) {
            any_live = true;
            break;
        };
        while (any_live and dealerMustHit(self.dealer, self.rules)) {
            const card = self.shoe.draw() catch return error.ShoeExhausted;
            self.dealer.add(card) catch return error.HandFull;
            try self.emit(.dealer_hit, null, card, 0);
        }
        try self.settle();
    }

    fn settle(self: *Round) RoundError!void {
        const dealer_value = self.dealer.value();
        const dealer_blackjack = self.dealer.isBlackjack();
        for (self.player_hands[0..self.hand_count], 0..) |h, index| {
            var credit: i64 = 0;
            if (h.status == .surrendered) credit = @divExact(h.wager, 2) else if (h.status == .busted) credit = 0 else if (h.isBlackjack() and !dealer_blackjack) credit = h.wager + @divExact(h.wager * self.rules.blackjack_payout.numerator, self.rules.blackjack_payout.denominator) else if (dealer_blackjack) credit = if (h.isBlackjack()) h.wager else 0 else if (dealer_value.bust or h.value().total > dealer_value.total) credit = h.wager * 2 else if (h.value().total == dealer_value.total) credit = h.wager;
            self.balance += credit;
            try self.emit(.hand_settled, @intCast(index), null, credit - h.wager);
        }
        self.phase = .settled;
        try self.emit(.round_settled, null, null, self.balance - self.initial_balance);
    }

    pub fn netProfit(self: Round) i64 {
        return self.balance - self.initial_balance;
    }
};

fn dealerCanPeek(rank: Rank) bool {
    return rank == .ace or rank == .ten or rank == .jack or rank == .queen or rank == .king;
}
fn dealerMustHit(hand: Hand, rules: BlackjackRules) bool {
    const value = hand.value();
    return !value.bust and (value.total < 17 or (value.total == 17 and value.soft and rules.dealerHitsSoft17()));
}

fn cards(comptime texts: []const []const u8) [texts.len]Card {
    var result: [texts.len]Card = undefined;
    for (texts, 0..) |text, i| result[i] = Card.parse(text) catch unreachable;
    return result;
}

test "deterministic player blackjack pays configured three to two" {
    const stack = cards(&.{ "As", "9c", "Kh", "7d" });
    var round = try Round.init(.{ .decks = 1 }, try Shoe.stacked(&stack), 1000, 100);
    try std.testing.expectEqual(Phase.settled, round.phase);
    try std.testing.expectEqual(@as(i64, 150), round.netProfit());
}

test "H17 draws while S17 stands" {
    const stack = cards(&.{ "Ts", "As", "7h", "6d", "2c" });
    var s17 = try Round.init(.{ .decks = 1 }, try Shoe.stacked(&stack), 1000, 100);
    try s17.apply(.stand);
    try std.testing.expectEqual(@as(u8, 2), s17.dealer.count);
    var h17 = try Round.init(.{ .decks = 1, .dealer_soft_17 = .hit }, try Shoe.stacked(&stack), 1000, 100);
    try h17.apply(.stand);
    try std.testing.expectEqual(@as(u8, 3), h17.dealer.count);
}

test "double draws exactly once and doubles exposure" {
    const stack = cards(&.{ "5s", "6c", "6h", "Td", "Kc", "2s" });
    var round = try Round.init(.{ .decks = 1 }, try Shoe.stacked(&stack), 1000, 100);
    try std.testing.expect(round.legalActions().double);
    try round.apply(.double);
    try std.testing.expect(round.player_hands[0].doubled);
    try std.testing.expectEqual(@as(i64, 200), round.netProfit());
}

test "split creates two independently settled hands" {
    const stack = cards(&.{ "8s", "6c", "8h", "Td", "3c", "2d", "Kh" });
    var round = try Round.init(.{ .decks = 1 }, try Shoe.stacked(&stack), 1000, 100);
    try round.apply(.split);
    try std.testing.expectEqual(@as(u8, 2), round.hand_count);
    try round.apply(.stand);
    try round.apply(.stand);
    try std.testing.expectEqual(@as(i64, 200), round.netProfit());
}

test "illegal action is transactional" {
    const stack = cards(&.{ "Ts", "6c", "7h", "Td" });
    var round = try Round.init(.{ .decks = 1 }, try Shoe.stacked(&stack), 1000, 100);
    const before = round;
    try std.testing.expectError(error.IllegalAction, round.apply(.split));
    try std.testing.expectEqualDeep(before, round);
}
