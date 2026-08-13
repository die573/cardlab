const std = @import("std");
const card_mod = @import("../card.zig");
const Rank = card_mod.Rank;
const BlackjackRules = @import("rules.zig").BlackjackRules;
const DoubleRule = @import("rules.zig").DoubleRule;
const SurrenderRule = @import("rules.zig").SurrenderRule;

pub const RankCount = enum(u4) { ace, two, three, four, five, six, seven, eight, nine, ten };

pub const ShoeCounts = struct {
    counts: [10]u16 = [_]u16{0} ** 10,

    pub fn full(decks: u8) ShoeCounts {
        var self = ShoeCounts{};
        for (0..9) |i| self.counts[i] = 4 * @as(u16, decks);
        self.counts[9] = 16 * @as(u16, decks);
        return self;
    }

    pub fn total(self: ShoeCounts) u16 {
        var result: u16 = 0;
        for (self.counts) |count| result += count;
        return result;
    }

    pub fn remove(self: *ShoeCounts, rank: RankCount) error{CardUnavailable}!void {
        const index = @intFromEnum(rank);
        if (self.counts[index] == 0) return error.CardUnavailable;
        self.counts[index] -= 1;
    }

    pub fn add(self: *ShoeCounts, rank: RankCount) void {
        self.counts[@intFromEnum(rank)] += 1;
    }
};

pub fn countRank(rank: Rank) RankCount {
    return switch (rank) {
        .ace => .ace,
        .two => .two,
        .three => .three,
        .four => .four,
        .five => .five,
        .six => .six,
        .seven => .seven,
        .eight => .eight,
        .nine => .nine,
        .ten, .jack, .queen, .king => .ten,
    };
}

pub const SolverHand = struct {
    hard_total: u8 = 0,
    aces: u8 = 0,
    cards: u8 = 0,
    pair: ?RankCount = null,
    from_split: bool = false,

    pub fn one(rank: RankCount, from_split: bool) SolverHand {
        var result = SolverHand{ .from_split = from_split };
        result.add(rank);
        return result;
    }

    pub fn two(a: RankCount, b: RankCount) SolverHand {
        var result = SolverHand{};
        result.add(a);
        result.add(b);
        result.pair = if (a == b) a else null;
        return result;
    }

    pub fn add(self: *SolverHand, rank: RankCount) void {
        self.hard_total += rankHardValue(rank);
        if (rank == .ace) self.aces += 1;
        self.cards += 1;
        if (self.cards > 2) self.pair = null;
    }

    pub fn total(self: SolverHand) u8 {
        return self.hard_total + if (self.aces > 0 and self.hard_total <= 11) @as(u8, 10) else 0;
    }
    pub fn soft(self: SolverHand) bool {
        return self.aces > 0 and self.hard_total <= 11;
    }
    pub fn busted(self: SolverHand) bool {
        return self.total() > 21;
    }
    pub fn blackjack(self: SolverHand) bool {
        return self.cards == 2 and !self.from_split and self.total() == 21;
    }
};

fn rankHardValue(rank: RankCount) u8 {
    return switch (rank) {
        .ace => 1,
        .two => 2,
        .three => 3,
        .four => 4,
        .five => 5,
        .six => 6,
        .seven => 7,
        .eight => 8,
        .nine => 9,
        .ten => 10,
    };
}

pub const SolverInput = struct {
    player: SolverHand,
    dealer_up: RankCount,
    remaining: ShoeCounts,
    /// True after an ace/ten peek has ruled out dealer blackjack.
    peeked_no_blackjack: bool = false,
    from_split_aces: bool = false,
};

pub const ActionValues = struct {
    stand: ?f64 = null,
    hit: ?f64 = null,
    double: ?f64 = null,
    split: ?f64 = null,
    surrender: ?f64 = null,

    pub fn best(self: ActionValues) ?struct { action: Action, ev: f64, gap: f64 } {
        var best_action: ?Action = null;
        var best_ev = -std.math.inf(f64);
        var second = -std.math.inf(f64);
        inline for (.{ Action.stand, Action.hit, Action.double, Action.split, Action.surrender }) |action| if (self.get(action)) |value| {
            if (value > best_ev) {
                second = best_ev;
                best_ev = value;
                best_action = action;
            } else if (value > second) second = value;
        };
        if (best_action == null) return null;
        return .{ .action = best_action.?, .ev = best_ev, .gap = if (std.math.isInf(second)) 0 else best_ev - second };
    }

    pub fn get(self: ActionValues, action: Action) ?f64 {
        return switch (action) {
            .stand => self.stand,
            .hit => self.hit,
            .double => self.double,
            .split => self.split,
            .surrender => self.surrender,
        };
    }
};

pub const Action = enum { stand, hit, double, split, surrender };

const PlayerKey = extern struct {
    counts: [10]u16,
    hard: u8,
    aces: u8,
    cards: u8,
    padding: u8 = 0,
};

pub const Solver = struct {
    allocator: std.mem.Allocator,
    rules: BlackjackRules,
    dealer_up: RankCount = .two,
    peeked_no_blackjack: bool = false,
    player_cache: std.AutoHashMap(PlayerKey, f64),

    pub fn init(allocator: std.mem.Allocator, rules: BlackjackRules) Solver {
        return .{ .allocator = allocator, .rules = rules, .player_cache = std.AutoHashMap(PlayerKey, f64).init(allocator) };
    }

    pub fn deinit(self: *Solver) void {
        self.player_cache.deinit();
    }

    pub fn evaluate(self: *Solver, input: SolverInput) !ActionValues {
        self.dealer_up = input.dealer_up;
        self.peeked_no_blackjack = input.peeked_no_blackjack;
        self.player_cache.clearRetainingCapacity();
        var values = ActionValues{};
        values.stand = try self.standEv(input.player, input.remaining);
        if (!input.player.busted() and input.player.total() < 21 and !(input.from_split_aces and !self.rules.hit_split_aces))
            values.hit = try self.hitEv(input.player, input.remaining);
        if (input.player.cards == 2 and doubleAllowed(self.rules.double_rule, input.player.total()) and (!input.player.from_split or self.rules.double_after_split))
            values.double = try self.doubleEv(input.player, input.remaining);
        if (input.player.pair != null and self.rules.maximum_splits > 0)
            values.split = try self.splitEv(input.player.pair.?, input.remaining);
        if (input.player.cards == 2 and !input.player.from_split and self.rules.surrender != .none)
            values.surrender = -0.5;
        return values;
    }

    fn hitEv(self: *Solver, hand: SolverHand, counts: ShoeCounts) !f64 {
        const key = PlayerKey{ .counts = counts.counts, .hard = hand.hard_total, .aces = hand.aces, .cards = hand.cards };
        if (self.player_cache.get(key)) |cached| return cached;
        const n = counts.total();
        if (n == 0) return self.standEv(hand, counts);
        var result: f64 = 0;
        for (counts.counts, 0..) |count, i| if (count > 0) {
            var next_counts = counts;
            const rank: RankCount = @enumFromInt(i);
            try next_counts.remove(rank);
            var next_hand = hand;
            next_hand.add(rank);
            const continuation: f64 = if (next_hand.busted()) -1 else if (next_hand.total() == 21)
                try self.standEv(next_hand, next_counts)
            else
                @max(try self.standEv(next_hand, next_counts), try self.hitEv(next_hand, next_counts));
            result += probability(count, n) * continuation;
        };
        try self.player_cache.put(key, result);
        return result;
    }

    fn doubleEv(self: *Solver, hand: SolverHand, counts: ShoeCounts) !f64 {
        const n = counts.total();
        if (n == 0) return 2 * try self.standEv(hand, counts);
        var result: f64 = 0;
        for (counts.counts, 0..) |count, i| if (count > 0) {
            var next_counts = counts;
            const rank: RankCount = @enumFromInt(i);
            try next_counts.remove(rank);
            var next_hand = hand;
            next_hand.add(rank);
            const unit = if (next_hand.busted()) @as(f64, -1) else try self.standEv(next_hand, next_counts);
            result += probability(count, n) * 2 * unit;
        };
        return result;
    }

    fn standEv(self: *Solver, player: SolverHand, counts: ShoeCounts) !f64 {
        if (player.busted()) return -1;
        const n = eligibleHoleTotal(counts, self.dealer_up, self.peeked_no_blackjack);
        if (n == 0) return compare(player, SolverHand.one(self.dealer_up, false), self.rules);
        var result: f64 = 0;
        for (counts.counts, 0..) |count, i| if (count > 0) {
            const rank: RankCount = @enumFromInt(i);
            if (!holeEligible(rank, self.dealer_up, self.peeked_no_blackjack)) continue;
            var next_counts = counts;
            try next_counts.remove(rank);
            var dealer = SolverHand.one(self.dealer_up, false);
            dealer.add(rank);
            const value = if (dealer.blackjack())
                (if (player.blackjack()) @as(f64, 0) else -1)
            else
                try self.dealerPlayEv(player, dealer, next_counts);
            result += probability(count, n) * value;
        };
        return result;
    }

    fn dealerPlayEv(self: *Solver, player: SolverHand, dealer: SolverHand, counts: ShoeCounts) !f64 {
        if (dealer.busted()) return 1;
        const total = dealer.total();
        if (total > 17 or (total == 17 and !(dealer.soft() and self.rules.dealerHitsSoft17()))) return compare(player, dealer, self.rules);
        const n = counts.total();
        if (n == 0) return compare(player, dealer, self.rules);
        var result: f64 = 0;
        for (counts.counts, 0..) |count, i| if (count > 0) {
            var next_counts = counts;
            const rank: RankCount = @enumFromInt(i);
            try next_counts.remove(rank);
            var next_dealer = dealer;
            next_dealer.add(rank);
            result += probability(count, n) * try self.dealerPlayEv(player, next_dealer, next_counts);
        };
        return result;
    }

    /// Exact joint enumeration of the first two split hands. Resplitting is deliberately
    /// excluded; the round engine supports it, while this correctness-first solver reports
    /// the EV of making the initial split under optimal hit/stand/DAS continuations.
    fn splitEv(self: *Solver, pair_rank: RankCount, counts: ShoeCounts) !f64 {
        const n1 = counts.total();
        if (n1 < 2) return error.InsufficientCards;
        var result: f64 = 0;
        for (counts.counts, 0..) |c1, i| if (c1 > 0) {
            var after1 = counts;
            const r1: RankCount = @enumFromInt(i);
            try after1.remove(r1);
            const n2 = after1.total();
            for (after1.counts, 0..) |c2, j| if (c2 > 0) {
                var after2 = after1;
                const r2: RankCount = @enumFromInt(j);
                try after2.remove(r2);
                var h1 = SolverHand.one(pair_rank, true);
                h1.add(r1);
                var h2 = SolverHand.one(pair_rank, true);
                h2.add(r2);
                const ev = try self.splitPlay(h1, h2, 0, 1, 1, after2, pair_rank == .ace);
                result += probability(c1, n1) * probability(c2, n2) * ev;
            };
        };
        return result;
    }

    fn splitPlay(self: *Solver, h1: SolverHand, h2: SolverHand, index: u2, mult1: u2, mult2: u2, counts: ShoeCounts, split_aces: bool) !f64 {
        if (index == 2) return @as(f64, @floatFromInt(mult1)) * try self.standEv(h1, counts) + @as(f64, @floatFromInt(mult2)) * try self.standEv(h2, counts);
        const current = if (index == 0) h1 else h2;
        if (current.busted() or current.total() == 21 or (split_aces and !self.rules.hit_split_aces))
            return self.splitPlay(h1, h2, index + 1, mult1, mult2, counts, split_aces);
        const stand_value = try self.splitPlay(h1, h2, index + 1, mult1, mult2, counts, split_aces);
        const n = counts.total();
        if (n == 0) return stand_value;
        var hit_value: f64 = 0;
        for (counts.counts, 0..) |count, i| if (count > 0) {
            var next_counts = counts;
            const rank: RankCount = @enumFromInt(i);
            try next_counts.remove(rank);
            var a = h1;
            var b = h2;
            if (index == 0) a.add(rank) else b.add(rank);
            hit_value += probability(count, n) * try self.splitPlay(a, b, if ((if (index == 0) a else b).busted()) index + 1 else index, mult1, mult2, next_counts, split_aces);
        };
        var best = @max(stand_value, hit_value);
        if (current.cards == 2 and self.rules.double_after_split and doubleAllowed(self.rules.double_rule, current.total())) {
            var double_value: f64 = 0;
            for (counts.counts, 0..) |count, i| if (count > 0) {
                var next_counts = counts;
                const rank: RankCount = @enumFromInt(i);
                try next_counts.remove(rank);
                var a = h1;
                var b = h2;
                if (index == 0) a.add(rank) else b.add(rank);
                double_value += probability(count, n) * try self.splitPlay(a, b, index + 1, if (index == 0) 2 else mult1, if (index == 1) 2 else mult2, next_counts, split_aces);
            };
            best = @max(best, double_value);
        }
        return best;
    }
};

fn probability(count: u16, total: u16) f64 {
    return @as(f64, @floatFromInt(count)) / @as(f64, @floatFromInt(total));
}
fn doubleAllowed(rule: DoubleRule, total: u8) bool {
    return switch (rule) {
        .any_two => true,
        .nine_to_eleven => total >= 9 and total <= 11,
        .ten_to_eleven => total >= 10 and total <= 11,
    };
}
fn holeEligible(hole: RankCount, up: RankCount, peeked: bool) bool {
    return !peeked or !((up == .ace and hole == .ten) or (up == .ten and hole == .ace));
}
fn eligibleHoleTotal(counts: ShoeCounts, up: RankCount, peeked: bool) u16 {
    var n: u16 = 0;
    for (counts.counts, 0..) |count, i| if (holeEligible(@enumFromInt(i), up, peeked)) {
        n += count;
    };
    return n;
}
fn compare(player: SolverHand, dealer: SolverHand, rules: BlackjackRules) f64 {
    if (player.busted()) return -1;
    if (dealer.busted()) return if (player.blackjack()) rules.blackjack_payout.value() else 1;
    if (dealer.blackjack()) return if (player.blackjack()) 0 else -1;
    if (player.blackjack()) return rules.blackjack_payout.value();
    return if (player.total() > dealer.total()) 1 else if (player.total() < dealer.total()) -1 else 0;
}

test "shoe composition is exact and removable" {
    var shoe = ShoeCounts.full(1);
    try std.testing.expectEqual(@as(u16, 52), shoe.total());
    try shoe.remove(.ten);
    try std.testing.expectEqual(@as(u16, 15), shoe.counts[9]);
}

test "solver hand handles soft totals and many aces" {
    var h = SolverHand.two(.ace, .ace);
    h.add(.nine);
    try std.testing.expectEqual(@as(u8, 21), h.total());
    h.add(.ace);
    try std.testing.expectEqual(@as(u8, 12), h.total());
}

test "stand EV is exact for a forced dealer bust shoe" {
    var counts = ShoeCounts{};
    counts.counts[@intFromEnum(RankCount.ten)] = 1;
    var solver = Solver.init(std.testing.allocator, .{ .decks = 1 });
    defer solver.deinit();
    const values = try solver.evaluate(.{ .player = SolverHand.two(.ten, .eight), .dealer_up = .six, .remaining = counts });
    try std.testing.expectApproxEqAbs(@as(f64, 1), values.stand.?, 1e-12);
}

test "surrender is minus half a wager" {
    var solver = Solver.init(std.testing.allocator, .{ .decks = 1, .surrender = .late });
    defer solver.deinit();
    var counts = ShoeCounts{};
    counts.counts[9] = 1;
    const values = try solver.evaluate(.{ .player = SolverHand.two(.ten, .six), .dealer_up = .ten, .remaining = counts, .peeked_no_blackjack = true });
    try std.testing.expectEqual(@as(f64, -0.5), values.surrender.?);
}
