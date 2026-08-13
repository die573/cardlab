const std = @import("std");
const Card = @import("../card.zig").Card;
const events = @import("events.zig");
const state = @import("state.zig");

pub const ReplayError = error{ EndOfHistory, BeginningOfHistory, InvalidEvent, StreetNotFound };

pub const ReplayPlayer = struct {
    stack: u64,
    committed_street: u64 = 0,
    committed_total: u64 = 0,
    folded: bool = false,
    all_in: bool = false,
    hole: [2]?Card = .{ null, null },
};

/// Logical state reconstructed exclusively from configuration and events.
/// Future deck order is not exposed, but is reproducible from the event seed.
pub const ReplayState = struct {
    game_id: u64,
    hand_id: u64,
    seed: u64 = 0,
    button: u8,
    street: events.Street = .preflop,
    players: [state.MAX_PLAYERS]ReplayPlayer = undefined,
    board: [5]?Card = .{ null, null, null, null, null },
    pot: u64 = 0,
    finished: bool = false,

    fn init(config: state.Config) ReplayState {
        var result: ReplayState = .{
            .game_id = config.game_id,
            .hand_id = config.hand_id,
            .button = config.button,
        };
        for (0..state.MAX_PLAYERS) |seat| {
            result.players[seat] = .{
                .stack = if (seat < config.player_count) config.stacks[seat] else 0,
            };
        }
        return result;
    }
};

pub const Replay = struct {
    config: state.Config,
    history: events.EventLog,
    cursor: u16 = 0,
    current: ReplayState,

    pub fn init(config: state.Config, history: events.EventLog) Replay {
        return .{ .config = config, .history = history, .current = ReplayState.init(config) };
    }

    pub fn forward(self: *Replay) ReplayError!events.Event {
        if (self.cursor >= self.history.len) return error.EndOfHistory;
        const event = self.history.items[self.cursor];
        try applyEvent(&self.current, event);
        self.cursor += 1;
        return event;
    }

    pub fn backward(self: *Replay) ReplayError!events.Event {
        if (self.cursor == 0) return error.BeginningOfHistory;
        const removed = self.history.items[self.cursor - 1];
        try self.jumpToCursor(self.cursor - 1);
        return removed;
    }

    /// Jump to the state immediately after the indexed event.
    pub fn jumpToEvent(self: *Replay, event_index: u16) ReplayError!void {
        if (event_index >= self.history.len) return error.InvalidEvent;
        try self.jumpToCursor(event_index + 1);
    }

    pub fn jumpToStreet(self: *Replay, target: events.Street) ReplayError!void {
        if (target == .preflop) {
            var end: u16 = 0;
            while (end < self.history.len) : (end += 1) {
                const kind = std.meta.activeTag(self.history.items[end].payload);
                if (kind == .player_checked or kind == .player_called or
                    kind == .player_bet or kind == .player_raised or
                    kind == .player_folded or kind == .player_all_in) break;
            }
            try self.jumpToCursor(end);
            return;
        }
        for (self.history.slice(), 0..) |event, index| {
            if (event.payload == .street_advanced and event.payload.street_advanced.street == target) {
                try self.jumpToCursor(@intCast(index + 1));
                return;
            }
            if (target == .finished and event.payload == .hand_finished) {
                try self.jumpToCursor(@intCast(index + 1));
                return;
            }
        }
        return error.StreetNotFound;
    }

    fn jumpToCursor(self: *Replay, target: u16) ReplayError!void {
        self.current = ReplayState.init(self.config);
        self.cursor = 0;
        while (self.cursor < target) _ = try self.forward();
    }
};

fn pay(view: *ReplayState, actor: ?u8, amount: u64) ReplayError!void {
    const seat = actor orelse return error.InvalidEvent;
    if (view.players[seat].stack < amount) return error.InvalidEvent;
    view.players[seat].stack -= amount;
    view.players[seat].committed_street += amount;
    view.players[seat].committed_total += amount;
    view.pot += amount;
    if (view.players[seat].stack == 0) view.players[seat].all_in = true;
}

pub fn applyEvent(view: *ReplayState, event: events.Event) ReplayError!void {
    if (event.game_id != view.game_id or event.hand_id != view.hand_id) return error.InvalidEvent;
    switch (event.payload) {
        .hand_started => |payload| view.seed = payload.seed,
        .button_assigned => |payload| view.button = payload.seat,
        .blind_posted => |payload| try pay(view, event.actor, payload.amount),
        .ante_posted => |payload| {
            const seat = event.actor orelse return error.InvalidEvent;
            if (view.players[seat].stack < payload.amount) return error.InvalidEvent;
            view.players[seat].stack -= payload.amount;
            view.players[seat].committed_total += payload.amount;
            view.pot += payload.amount;
            if (view.players[seat].stack == 0) view.players[seat].all_in = true;
        },
        .hole_card_dealt => |payload| {
            const seat = event.actor orelse return error.InvalidEvent;
            if (payload.ordinal >= 2) return error.InvalidEvent;
            view.players[seat].hole[payload.ordinal] = payload.card;
        },
        .card_burned, .player_checked => {},
        .player_folded => {
            const seat = event.actor orelse return error.InvalidEvent;
            view.players[seat].folded = true;
        },
        .player_called => |payload| try pay(view, event.actor, payload.amount),
        .player_bet => |payload| {
            const seat = event.actor orelse return error.InvalidEvent;
            try pay(view, event.actor, payload.amount - view.players[seat].committed_street);
        },
        .player_raised => |payload| {
            const seat = event.actor orelse return error.InvalidEvent;
            try pay(view, event.actor, payload.to - view.players[seat].committed_street);
        },
        .player_all_in => |payload| try pay(view, event.actor, payload.amount),
        .uncalled_bet_returned => |payload| {
            const seat = event.actor orelse return error.InvalidEvent;
            if (view.players[seat].committed_total < payload.amount or view.pot < payload.amount) return error.InvalidEvent;
            view.players[seat].committed_total -= payload.amount;
            view.players[seat].committed_street -|= payload.amount;
            view.players[seat].stack += payload.amount;
            view.pot -= payload.amount;
        },
        .street_advanced => |payload| {
            view.street = payload.street;
            for (&view.players) |*player| player.committed_street = 0;
        },
        .community_card_dealt => |payload| {
            if (payload.board_index >= 5) return error.InvalidEvent;
            view.board[payload.board_index] = payload.card;
        },
        .showdown_started, .hand_revealed, .pot_created => {},
        .pot_awarded => |payload| {
            const seat = event.actor orelse return error.InvalidEvent;
            if (view.pot < payload.amount) return error.InvalidEvent;
            view.pot -= payload.amount;
            view.players[seat].stack += payload.amount;
        },
        .hand_finished => {
            view.street = .finished;
            view.finished = true;
            for (&view.players) |*player| {
                player.committed_street = 0;
                player.committed_total = 0;
            }
        },
    }
}

fn testConfig() state.Config {
    var config = state.Config{
        .player_count = 2,
        .button = 0,
        .small_blind = 5,
        .big_blind = 10,
        .stacks = [_]u64{0} ** state.MAX_PLAYERS,
    };
    config.stacks[0] = 100;
    config.stacks[1] = 100;
    return config;
}

test "replay forward backward and jumps" {
    const config = testConfig();
    var hand = try state.State.init(config, 77);
    try hand.applyAction(0, .call);
    try hand.applyAction(1, .check);
    var replay = Replay.init(config, hand.history);
    try replay.jumpToStreet(.flop);
    try std.testing.expectEqual(events.Street.flop, replay.current.street);
    try std.testing.expect(replay.current.board[0] != null);
    const cursor = replay.cursor;
    _ = try replay.backward();
    try std.testing.expectEqual(cursor - 1, replay.cursor);
    try replay.jumpToEvent(hand.history.len - 1);
    try std.testing.expectEqual(hand.history.len, replay.cursor);
}

test "replay final chips match fold-completed engine" {
    const config = testConfig();
    var hand = try state.State.init(config, 78);
    try hand.applyAction(0, .{ .raise_to = 30 });
    try hand.applyAction(1, .fold);
    var replay = Replay.init(config, hand.history);
    try replay.jumpToStreet(.preflop);
    try std.testing.expectEqual(events.Street.preflop, replay.current.street);
    try std.testing.expectEqual(@as(u64, 15), replay.current.pot);
    try replay.jumpToStreet(.finished);
    try std.testing.expect(replay.current.finished);
    try replay.jumpToEvent(0);
    while (replay.cursor < replay.history.len) _ = try replay.forward();
    try std.testing.expectEqual(hand.players[0].stack, replay.current.players[0].stack);
    try std.testing.expectEqual(hand.players[1].stack, replay.current.players[1].stack);
    try std.testing.expectEqual(@as(u64, 0), replay.current.pot);
}
