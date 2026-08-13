const std = @import("std");
const Card = @import("../card.zig").Card;
const Deck = @import("../deck.zig").Deck;
const Rng = @import("../rng.zig").Rng;
const evaluator = @import("evaluator.zig");
const events = @import("events.zig");

pub const MAX_PLAYERS: usize = 9;
pub const MAX_POTS: usize = 9;
pub const Street = events.Street;

pub const Config = struct {
    game_id: u64 = 1,
    hand_id: u64 = 1,
    player_count: u8,
    button: u8,
    small_blind: u64,
    big_blind: u64,
    ante: u64 = 0,
    stacks: [MAX_PLAYERS]u64,
};

pub const PlayerStatus = enum { active, folded, all_in };

pub const Player = struct {
    starting_stack: u64,
    stack: u64,
    committed_street: u64 = 0,
    committed_total: u64 = 0,
    hole: [2]Card = undefined,
    hole_count: u8 = 0,
    status: PlayerStatus = .active,
    /// False after acting until a full raise reopens action.
    can_raise: bool = true,
};

pub const Pot = struct {
    amount: u64,
    eligible_mask: u16,
};

pub const Action = union(enum) {
    fold,
    check,
    call,
    /// Total chips committed by the player on this street after the bet.
    bet: u64,
    /// Total chips committed by the player on this street after the raise.
    raise_to: u64,
    all_in,
};

pub const LegalActions = struct {
    fold: bool = false,
    check: bool = false,
    call: bool = false,
    bet: bool = false,
    raise: bool = false,
    all_in: bool = false,
    amount_to_call: u64 = 0,
    min_bet: u64 = 0,
    min_raise_to: u64 = 0,
    max_to: u64 = 0,
};

pub const StateError = error{
    InvalidConfiguration,
    InvalidSeat,
    HandFinished,
    NotPlayersTurn,
    IllegalAction,
    InvalidAmount,
    EventCapacityExceeded,
    DeckExhausted,
    DuplicateCard,
};

pub const State = struct {
    config: Config,
    rng: Rng,
    deck: Deck,
    players: [MAX_PLAYERS]Player = undefined,
    board: [5]Card = undefined,
    board_count: u8 = 0,
    street: Street = .preflop,
    actor: ?u8 = null,
    small_blind_seat: u8 = 0,
    big_blind_seat: u8 = 0,
    current_bet: u64 = 0,
    min_raise: u64 = 0,
    pending_mask: u16 = 0,
    pots: [MAX_POTS]Pot = undefined,
    pot_count: u8 = 0,
    history: events.EventLog = .{},

    pub fn init(config: Config, seed: u64) StateError!State {
        if (config.player_count < 2 or config.player_count > MAX_PLAYERS or
            config.button >= config.player_count or config.small_blind == 0 or
            config.big_blind < config.small_blind)
            return error.InvalidConfiguration;
        for (0..config.player_count) |seat| {
            if (config.stacks[seat] == 0) return error.InvalidConfiguration;
        }

        var result: State = undefined;
        result.config = config;
        result.rng = Rng.init(seed);
        result.deck = Deck.initOrdered();
        result.deck.shuffle(&result.rng);
        result.board_count = 0;
        result.street = .preflop;
        result.actor = null;
        result.current_bet = config.big_blind;
        result.min_raise = config.big_blind;
        result.pending_mask = 0;
        result.pot_count = 0;
        result.history = .{};
        for (0..MAX_PLAYERS) |seat| {
            result.players[seat] = .{
                .starting_stack = if (seat < config.player_count) config.stacks[seat] else 0,
                .stack = if (seat < config.player_count) config.stacks[seat] else 0,
                .status = if (seat < config.player_count) .active else .folded,
            };
        }

        try result.emit(null, .public, .{ .hand_started = .{
            .player_count = config.player_count,
            .seed = seed,
        } });
        try result.emit(null, .public, .{ .button_assigned = .{ .seat = config.button } });

        if (config.ante > 0) {
            for (0..config.player_count) |seat| {
                const amount = @min(result.players[seat].stack, config.ante);
                result.players[seat].stack -= amount;
                result.players[seat].committed_total += amount;
                if (result.players[seat].stack == 0) result.players[seat].status = .all_in;
                try result.emit(@intCast(seat), .public, .{ .ante_posted = .{ .amount = amount } });
            }
        }

        if (config.player_count == 2) {
            result.small_blind_seat = config.button;
            result.big_blind_seat = result.nextSeat(config.button);
        } else {
            result.small_blind_seat = result.nextSeat(config.button);
            result.big_blind_seat = result.nextSeat(result.small_blind_seat);
        }
        const sb_amount = result.takeChips(result.small_blind_seat, config.small_blind);
        try result.emit(result.small_blind_seat, .public, .{ .blind_posted = .{ .amount = sb_amount, .big = false } });
        const bb_amount = result.takeChips(result.big_blind_seat, config.big_blind);
        try result.emit(result.big_blind_seat, .public, .{ .blind_posted = .{ .amount = bb_amount, .big = true } });

        // Deal clockwise from the seat left of the button, one card at a time.
        const first_dealt = result.nextSeat(config.button);
        for (0..2) |ordinal| {
            var seat = first_dealt;
            for (0..config.player_count) |_| {
                const card = result.deck.draw() catch return error.DeckExhausted;
                result.players[seat].hole[ordinal] = card;
                result.players[seat].hole_count += 1;
                try result.emit(seat, .{ .player = seat }, .{ .hole_card_dealt = .{
                    .card = card,
                    .ordinal = @intCast(ordinal),
                } });
                seat = result.nextSeat(seat);
            }
        }

        for (0..config.player_count) |seat| {
            if (result.players[seat].status == .active)
                result.pending_mask |= seatBit(@intCast(seat));
        }
        result.actor = result.firstPendingAfter(result.big_blind_seat);
        try result.finishRoundsIfNecessary();
        return result;
    }

    pub fn currentActor(self: *const State) ?u8 {
        return self.actor;
    }

    pub fn isTerminal(self: *const State) bool {
        return self.street == .finished;
    }

    pub fn potTotal(self: *const State) u64 {
        var total: u64 = 0;
        for (0..self.config.player_count) |seat| total += self.players[seat].committed_total;
        return total;
    }

    pub fn totalChips(self: *const State) u64 {
        var total: u64 = self.potTotal();
        for (0..self.config.player_count) |seat| total += self.players[seat].stack;
        return total;
    }

    pub fn legalActions(self: *const State) LegalActions {
        const seat = self.actor orelse return .{};
        const player = self.players[seat];
        if (player.status != .active) return .{};
        const owed = self.current_bet -| player.committed_street;
        const max_to = player.committed_street + player.stack;
        const opponent_can_call = self.hasOtherActionable(seat);
        var legal = LegalActions{
            .fold = true,
            .check = owed == 0,
            .call = owed > 0 and player.stack > 0,
            .amount_to_call = @min(owed, player.stack),
            .max_to = max_to,
        };
        if (self.current_bet == 0 and opponent_can_call and player.stack > 0) {
            legal.min_bet = @min(self.config.big_blind, player.stack);
            legal.bet = max_to >= self.config.big_blind;
        } else if (self.current_bet > 0 and opponent_can_call and player.can_raise) {
            legal.min_raise_to = self.current_bet + self.min_raise;
            legal.raise = max_to >= legal.min_raise_to;
        }
        legal.all_in = player.stack > 0 and
            (max_to <= self.current_bet or player.can_raise) and
            (max_to <= self.current_bet or opponent_can_call);
        return legal;
    }

    /// Transactional transition: all validation and derived events are applied
    /// to a copy, and the caller's state changes only after complete success.
    pub fn applyAction(self: *State, seat: u8, action: Action) StateError!void {
        if (self.isTerminal()) return error.HandFinished;
        if (seat >= self.config.player_count) return error.InvalidSeat;
        if (self.actor == null or self.actor.? != seat) return error.NotPlayersTurn;
        var next = self.*;
        try next.applyActionUnchecked(seat, action);
        self.* = next;
    }

    fn applyActionUnchecked(self: *State, seat: u8, action: Action) StateError!void {
        const legal = self.legalActions();
        const old_bet = self.current_bet;
        switch (action) {
            .fold => {
                if (!legal.fold) return error.IllegalAction;
                self.players[seat].status = .folded;
                self.players[seat].can_raise = false;
                try self.emit(seat, .public, .{ .player_folded = {} });
            },
            .check => {
                if (!legal.check) return error.IllegalAction;
                self.players[seat].can_raise = false;
                try self.emit(seat, .public, .{ .player_checked = {} });
            },
            .call => {
                if (!legal.call) return error.IllegalAction;
                const paid = self.takeChips(seat, legal.amount_to_call);
                self.players[seat].can_raise = false;
                try self.emit(seat, .public, .{ .player_called = .{ .amount = paid } });
            },
            .bet => |target| {
                if (self.current_bet != 0 or !self.hasOtherActionable(seat)) return error.IllegalAction;
                if (target < self.config.big_blind or target > legal.max_to) return error.InvalidAmount;
                if (target == legal.max_to) return error.IllegalAction; // spell this as all_in
                _ = self.takeChips(seat, target - self.players[seat].committed_street);
                self.current_bet = target;
                self.min_raise = target;
                self.reopenAfterFullRaise(seat);
                try self.emit(seat, .public, .{ .player_bet = .{ .amount = target } });
            },
            .raise_to => |target| {
                if (!legal.raise) return error.IllegalAction;
                if (target < legal.min_raise_to or target > legal.max_to) return error.InvalidAmount;
                if (target == legal.max_to) return error.IllegalAction; // spell this as all_in
                _ = self.takeChips(seat, target - self.players[seat].committed_street);
                self.current_bet = target;
                self.min_raise = target - old_bet;
                self.reopenAfterFullRaise(seat);
                try self.emit(seat, .public, .{ .player_raised = .{
                    .from = old_bet,
                    .to = target,
                    .full_raise = true,
                } });
            },
            .all_in => {
                if (!legal.all_in) return error.IllegalAction;
                const amount = self.players[seat].stack;
                const target = self.players[seat].committed_street + amount;
                const increment = target -| old_bet;
                const full_raise = target > old_bet and
                    ((old_bet == 0 and target >= self.config.big_blind) or
                        (old_bet > 0 and increment >= self.min_raise));
                _ = self.takeChips(seat, amount);
                if (target > old_bet) {
                    self.current_bet = target;
                    if (full_raise) {
                        self.min_raise = if (old_bet == 0) target else increment;
                        self.reopenAfterFullRaise(seat);
                    }
                }
                self.players[seat].can_raise = false;
                try self.emit(seat, .public, .{ .player_all_in = .{
                    .amount = amount,
                    .to = target,
                    .full_raise = full_raise,
                } });
            },
        }

        self.pending_mask &= ~seatBit(seat);
        // A partial all-in raise makes everyone below the new price respond,
        // but does not restore can_raise for players who already acted.
        if (self.current_bet > old_bet) {
            for (0..self.config.player_count) |other| {
                if (other != seat and self.players[other].status == .active and
                    self.players[other].committed_street < self.current_bet)
                    self.pending_mask |= seatBit(@intCast(other));
            }
        }

        if (self.nonFoldedCount() == 1) {
            try self.finishByFold();
            return;
        }
        self.actor = self.firstPendingAfter(seat);
        try self.finishRoundsIfNecessary();
    }

    fn finishRoundsIfNecessary(self: *State) StateError!void {
        while (self.street != .finished and self.nonFoldedCount() > 1) {
            if (self.pending_mask != 0 and self.actor != null) return;
            if (self.street == .river) {
                try self.runShowdown();
                return;
            }
            try self.advanceStreet();
            if (self.actionableCount() >= 2 and self.pending_mask != 0) return;
            // With zero or one player able to act, no further betting can occur.
            self.pending_mask = 0;
            self.actor = null;
        }
    }

    fn advanceStreet(self: *State) StateError!void {
        const next: Street = switch (self.street) {
            .preflop => .flop,
            .flop => .turn,
            .turn => .river,
            else => return error.IllegalAction,
        };
        _ = self.deck.draw() catch return error.DeckExhausted; // burn stays hidden
        const count: usize = if (next == .flop) 3 else 1;
        for (0..count) |_| {
            const card = self.deck.draw() catch return error.DeckExhausted;
            self.board[self.board_count] = card;
            try self.emit(null, .public, .{ .community_card_dealt = .{
                .card = card,
                .board_index = self.board_count,
            } });
            self.board_count += 1;
        }
        self.street = next;
        try self.emit(null, .public, .{ .street_advanced = .{ .street = next } });
        self.current_bet = 0;
        self.min_raise = self.config.big_blind;
        self.pending_mask = 0;
        for (0..self.config.player_count) |seat| {
            self.players[seat].committed_street = 0;
            self.players[seat].can_raise = self.players[seat].status == .active;
            if (self.players[seat].status == .active)
                self.pending_mask |= seatBit(@intCast(seat));
        }
        self.actor = self.firstPendingAfter(self.config.button);
    }

    fn runShowdown(self: *State) StateError!void {
        try self.returnUncalled();
        self.street = .showdown;
        self.actor = null;
        try self.emit(null, .public, .{ .street_advanced = .{ .street = .showdown } });
        try self.emit(null, .public, .{ .showdown_started = {} });
        for (0..self.config.player_count) |seat| {
            if (self.players[seat].status != .folded) {
                try self.emit(@intCast(seat), .public, .{ .hand_revealed = .{
                    .first = self.players[seat].hole[0],
                    .second = self.players[seat].hole[1],
                } });
            }
        }
        try self.createAndAwardSidePots();
        try self.finishEvent();
    }

    fn finishByFold(self: *State) StateError!void {
        try self.returnUncalled();
        var winner: u8 = 0;
        for (0..self.config.player_count) |seat| {
            if (self.players[seat].status != .folded) {
                winner = @intCast(seat);
                break;
            }
        }
        const amount = self.potTotal();
        if (amount > 0) {
            self.pots[0] = .{ .amount = amount, .eligible_mask = seatBit(winner) };
            self.pot_count = 1;
            try self.emit(null, .public, .{ .pot_created = .{
                .pot_index = 0,
                .amount = amount,
                .eligible_mask = seatBit(winner),
            } });
            self.players[winner].stack += amount;
            try self.emit(winner, .public, .{ .pot_awarded = .{ .pot_index = 0, .amount = amount } });
            self.clearCommitments();
        }
        try self.finishEvent();
    }

    fn returnUncalled(self: *State) StateError!void {
        var highest: u64 = 0;
        var highest_seat: ?u8 = null;
        var second: u64 = 0;
        for (0..self.config.player_count) |seat| {
            const value = self.players[seat].committed_total;
            if (value > highest) {
                second = highest;
                highest = value;
                highest_seat = @intCast(seat);
            } else if (value > second) second = value;
        }
        if (highest_seat) |seat| {
            if (highest > second) {
                const amount = highest - second;
                self.players[seat].committed_total -= amount;
                self.players[seat].committed_street -|= amount;
                self.players[seat].stack += amount;
                try self.emit(seat, .public, .{ .uncalled_bet_returned = .{ .amount = amount } });
            }
        }
    }

    fn createAndAwardSidePots(self: *State) StateError!void {
        var previous: u64 = 0;
        while (true) {
            var level: ?u64 = null;
            for (0..self.config.player_count) |seat| {
                const contribution = self.players[seat].committed_total;
                if (contribution > previous and (level == null or contribution < level.?))
                    level = contribution;
            }
            if (level == null) break;
            var contributors: u8 = 0;
            var eligible: u16 = 0;
            for (0..self.config.player_count) |seat| {
                if (self.players[seat].committed_total >= level.?) {
                    contributors += 1;
                    if (self.players[seat].status != .folded)
                        eligible |= seatBit(@intCast(seat));
                }
            }
            const amount = (level.? - previous) * contributors;
            if (amount > 0) {
                const pot_index = self.pot_count;
                self.pots[pot_index] = .{ .amount = amount, .eligible_mask = eligible };
                self.pot_count += 1;
                try self.emit(null, .public, .{ .pot_created = .{
                    .pot_index = pot_index,
                    .amount = amount,
                    .eligible_mask = eligible,
                } });
                try self.awardPot(pot_index);
            }
            previous = level.?;
        }
        self.clearCommitments();
    }

    fn awardPot(self: *State, pot_index: u8) StateError!void {
        const pot = self.pots[pot_index];
        var winners: u16 = 0;
        var best: evaluator.HandValue = 0;
        for (0..self.config.player_count) |seat| {
            if ((pot.eligible_mask & seatBit(@intCast(seat))) == 0) continue;
            const seven = [7]Card{
                self.players[seat].hole[0], self.players[seat].hole[1],
                self.board[0],              self.board[1],
                self.board[2],              self.board[3],
                self.board[4],
            };
            const value = evaluator.evaluate7(seven) catch return error.DuplicateCard;
            if (winners == 0 or value > best) {
                best = value;
                winners = seatBit(@intCast(seat));
            } else if (value == best) winners |= seatBit(@intCast(seat));
        }
        const winner_count: u64 = @popCount(winners);
        const share = pot.amount / winner_count;
        var odd = pot.amount % winner_count;
        // Odd chips go clockwise from the first seat left of the button.
        var seat = self.nextSeat(self.config.button);
        for (0..self.config.player_count) |_| {
            if ((winners & seatBit(seat)) != 0) {
                const award = share + @as(u64, if (odd > 0) 1 else 0);
                if (odd > 0) odd -= 1;
                self.players[seat].stack += award;
                try self.emit(seat, .public, .{ .pot_awarded = .{
                    .pot_index = pot_index,
                    .amount = award,
                } });
            }
            seat = self.nextSeat(seat);
        }
    }

    fn finishEvent(self: *State) StateError!void {
        self.street = .finished;
        self.actor = null;
        self.pending_mask = 0;
        try self.emit(null, .public, .{ .hand_finished = {} });
    }

    fn clearCommitments(self: *State) void {
        for (0..self.config.player_count) |seat| {
            self.players[seat].committed_total = 0;
            self.players[seat].committed_street = 0;
        }
    }

    fn reopenAfterFullRaise(self: *State, raiser: u8) void {
        self.pending_mask = 0;
        for (0..self.config.player_count) |seat| {
            if (self.players[seat].status == .active) {
                self.players[seat].can_raise = seat != raiser;
                if (seat != raiser) self.pending_mask |= seatBit(@intCast(seat));
            }
        }
    }

    fn takeChips(self: *State, seat: u8, requested: u64) u64 {
        const amount = @min(requested, self.players[seat].stack);
        self.players[seat].stack -= amount;
        self.players[seat].committed_street += amount;
        self.players[seat].committed_total += amount;
        if (self.players[seat].stack == 0) self.players[seat].status = .all_in;
        return amount;
    }

    fn emit(self: *State, actor: ?u8, channel: events.Channel, payload: events.Payload) StateError!void {
        self.history.append(.{
            .game_id = self.config.game_id,
            .hand_id = self.config.hand_id,
            .sequence = self.history.len,
            .actor = actor,
            .channel = channel,
            .payload = payload,
        }) catch return error.EventCapacityExceeded;
    }

    fn nextSeat(self: *const State, seat: u8) u8 {
        return (seat + 1) % self.config.player_count;
    }

    fn firstPendingAfter(self: *const State, after: u8) ?u8 {
        var seat = self.nextSeat(after);
        for (0..self.config.player_count) |_| {
            if ((self.pending_mask & seatBit(seat)) != 0 and self.players[seat].status == .active)
                return seat;
            seat = self.nextSeat(seat);
        }
        return null;
    }

    fn nonFoldedCount(self: *const State) u8 {
        var count: u8 = 0;
        for (0..self.config.player_count) |seat| {
            if (self.players[seat].status != .folded) count += 1;
        }
        return count;
    }

    fn actionableCount(self: *const State) u8 {
        var count: u8 = 0;
        for (0..self.config.player_count) |seat| {
            if (self.players[seat].status == .active) count += 1;
        }
        return count;
    }

    fn hasOtherActionable(self: *const State, actor: u8) bool {
        for (0..self.config.player_count) |seat|
            if (seat != actor and self.players[seat].status == .active) return true;
        return false;
    }
};

fn seatBit(seat: u8) u16 {
    return @as(u16, 1) << @intCast(seat);
}

fn configFor(stacks: []const u64, button: u8) Config {
    var result = Config{
        .player_count = @intCast(stacks.len),
        .button = button,
        .small_blind = 5,
        .big_blind = 10,
        .stacks = [_]u64{0} ** MAX_PLAYERS,
    };
    @memcpy(result.stacks[0..stacks.len], stacks);
    return result;
}

test "heads-up button posts small blind and acts first preflop" {
    const cfg = configFor(&.{ 100, 100 }, 0);
    const state = try State.init(cfg, 42);
    try std.testing.expectEqual(@as(u8, 0), state.small_blind_seat);
    try std.testing.expectEqual(@as(u8, 1), state.big_blind_seat);
    try std.testing.expectEqual(@as(?u8, 0), state.currentActor());
    try std.testing.expectEqual(@as(u64, 5), state.legalActions().amount_to_call);
    try std.testing.expectEqual(@as(u64, 200), state.totalChips());
}

test "illegal action is transactional" {
    var state = try State.init(configFor(&.{ 100, 100 }, 0), 7);
    const before = state;
    try std.testing.expectError(error.IllegalAction, state.applyAction(0, .check));
    try std.testing.expectEqualDeep(before, state);
}

test "minimum raise and partial all-in do not reopen prior actor" {
    const cfg = configFor(&.{ 100, 100, 25 }, 0);
    var state = try State.init(cfg, 8);
    // Button 0, blinds 1/2, actor 0 raises to 20, seat 1 calls, seat 2 can
    // only raise all-in to 25: five chips is less than the ten-chip minimum.
    try state.applyAction(0, .{ .raise_to = 20 });
    try state.applyAction(1, .call);
    try state.applyAction(2, .all_in);
    try std.testing.expectEqual(@as(?u8, 0), state.currentActor());
    try std.testing.expect(!state.players[0].can_raise);
    try std.testing.expect(!state.legalActions().raise);
    try std.testing.expect(state.legalActions().call);
    try std.testing.expectEqual(@as(u64, 5), state.legalActions().amount_to_call);
}

test "fold win returns uncalled raise and conserves chips" {
    var state = try State.init(configFor(&.{ 100, 100 }, 0), 9);
    try state.applyAction(0, .{ .raise_to = 30 });
    try state.applyAction(1, .fold);
    try std.testing.expect(state.isTerminal());
    try std.testing.expectEqual(@as(u64, 200), state.players[0].stack + state.players[1].stack);
    try std.testing.expectEqual(@as(u64, 0), state.potTotal());
}

test "three-way all-ins create main and side pots" {
    var state = try State.init(configFor(&.{ 30, 60, 100 }, 0), 10);
    try state.applyAction(0, .all_in);
    try state.applyAction(1, .all_in);
    // With both opponents already all-in, unmatched excess cannot be wagered.
    try state.applyAction(2, .call);
    try std.testing.expect(state.isTerminal());
    try std.testing.expectEqual(@as(u8, 2), state.pot_count);
    try std.testing.expectEqual(@as(u64, 90), state.pots[0].amount);
    try std.testing.expectEqual(@as(u64, 60), state.pots[1].amount);
    var chips: u64 = 0;
    for (0..3) |seat| chips += state.players[seat].stack;
    try std.testing.expectEqual(@as(u64, 190), chips);
}

test "antes enter the pot but do not discount preflop calls" {
    var config = configFor(&.{ 100, 100, 100 }, 0);
    config.ante = 2;
    const hand = try State.init(config, 11);
    try std.testing.expectEqual(@as(?u8, 0), hand.currentActor());
    try std.testing.expectEqual(@as(u64, 10), hand.legalActions().amount_to_call);
    try std.testing.expectEqual(@as(u64, 21), hand.potTotal());
}

test "tied odd chip goes to first winner left of button" {
    var hand = try State.init(configFor(&.{ 100, 100, 100 }, 0), 12);
    for (0..3) |seat| {
        hand.players[seat].stack = 95;
        hand.players[seat].committed_total = 5;
        hand.players[seat].committed_street = 5;
        hand.players[seat].status = if (seat == 2) .folded else .active;
    }
    hand.board = .{
        try Card.parse("As"), try Card.parse("Ks"), try Card.parse("Qs"),
        try Card.parse("Js"), try Card.parse("Ts"),
    };
    hand.board_count = 5;
    hand.players[0].hole = .{ try Card.parse("2c"), try Card.parse("3d") };
    hand.players[1].hole = .{ try Card.parse("4c"), try Card.parse("5d") };
    hand.players[2].hole = .{ try Card.parse("6c"), try Card.parse("7d") };
    hand.pot_count = 0;
    try hand.createAndAwardSidePots();
    try std.testing.expectEqual(@as(u64, 102), hand.players[0].stack);
    try std.testing.expectEqual(@as(u64, 103), hand.players[1].stack);
    try std.testing.expectEqual(@as(u64, 95), hand.players[2].stack);
}

test "check sequence advances streets and deterministic board" {
    var first = try State.init(configFor(&.{ 100, 100 }, 0), 123);
    try first.applyAction(0, .call);
    try first.applyAction(1, .check);
    try std.testing.expectEqual(Street.flop, first.street);
    try std.testing.expectEqual(@as(u8, 3), first.board_count);
    try std.testing.expectEqual(@as(?u8, 1), first.currentActor());

    var second = try State.init(configFor(&.{ 100, 100 }, 0), 123);
    try second.applyAction(0, .call);
    try second.applyAction(1, .check);
    for (0..3) |index| try std.testing.expectEqual(first.board[index].value, second.board[index].value);
}

test "hundreds of nine-handed call-check hands conserve chips and event order" {
    const stacks = [_]u64{100} ** MAX_PLAYERS;
    for (0..200) |seed| {
        var hand = try State.init(configFor(&stacks, @intCast(seed % MAX_PLAYERS)), seed);
        while (!hand.isTerminal()) {
            const actor = hand.currentActor() orelse return error.TestUnexpectedResult;
            const legal = hand.legalActions();
            if (legal.call) {
                try hand.applyAction(actor, .call);
            } else if (legal.check) {
                try hand.applyAction(actor, .check);
            } else {
                return error.TestUnexpectedResult;
            }
        }
        var total: u64 = 0;
        for (0..MAX_PLAYERS) |seat| total += hand.players[seat].stack;
        try std.testing.expectEqual(@as(u64, 900), total);
        try std.testing.expectEqual(@as(u64, 0), hand.potTotal());
        for (hand.history.slice(), 0..) |event, sequence| {
            try std.testing.expectEqual(@as(u32, @intCast(sequence)), event.sequence);
            try std.testing.expectEqual(hand.config.game_id, event.game_id);
            try std.testing.expectEqual(hand.config.hand_id, event.hand_id);
        }
    }
}
