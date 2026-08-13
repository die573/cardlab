const Card = @import("../card.zig").Card;

pub const MAX_EVENTS: usize = 256;

pub const Street = enum(u3) {
    preflop,
    flop,
    turn,
    river,
    showdown,
    finished,
};

/// Events are stored by value. Once appended to a hand history they are never
/// mutated. Private events make the eventual server boundary explicit today.
pub const Channel = union(enum) {
    public,
    player: u8,
    omniscient,
};

pub const Kind = enum {
    hand_started,
    button_assigned,
    blind_posted,
    ante_posted,
    hole_card_dealt,
    card_burned,
    player_checked,
    player_called,
    player_bet,
    player_raised,
    player_folded,
    player_all_in,
    uncalled_bet_returned,
    street_advanced,
    community_card_dealt,
    showdown_started,
    hand_revealed,
    pot_created,
    pot_awarded,
    hand_finished,
};

pub const Payload = union(Kind) {
    hand_started: struct { player_count: u8, seed: u64 },
    button_assigned: struct { seat: u8 },
    blind_posted: struct { amount: u64, big: bool },
    ante_posted: struct { amount: u64 },
    hole_card_dealt: struct { card: Card, ordinal: u8 },
    card_burned: struct { card: Card },
    player_checked: void,
    player_called: struct { amount: u64 },
    player_bet: struct { amount: u64 },
    player_raised: struct { from: u64, to: u64, full_raise: bool },
    player_folded: void,
    player_all_in: struct { amount: u64, to: u64, full_raise: bool },
    uncalled_bet_returned: struct { amount: u64 },
    street_advanced: struct { street: Street },
    community_card_dealt: struct { card: Card, board_index: u8 },
    showdown_started: void,
    hand_revealed: struct { first: Card, second: Card },
    pot_created: struct { pot_index: u8, amount: u64, eligible_mask: u16 },
    pot_awarded: struct { pot_index: u8, amount: u64 },
    hand_finished: void,
};

pub const Event = struct {
    game_id: u64,
    hand_id: u64,
    sequence: u32,
    actor: ?u8,
    channel: Channel,
    payload: Payload,

    pub fn kind(self: Event) Kind {
        return std.meta.activeTag(self.payload);
    }
};

const std = @import("std");

pub const EventLog = struct {
    items: [MAX_EVENTS]Event = undefined,
    len: u16 = 0,

    pub fn slice(self: *const EventLog) []const Event {
        return self.items[0..self.len];
    }

    pub fn append(self: *EventLog, event: Event) error{EventCapacityExceeded}!void {
        if (self.len == MAX_EVENTS) return error.EventCapacityExceeded;
        self.items[self.len] = event;
        self.len += 1;
    }
};

/// Return whether an event is safe to send on the public channel or to the
/// requested player. Omniscient events never cross a normal player boundary.
pub fn visibleTo(event: Event, viewer: ?u8) bool {
    return switch (event.channel) {
        .public => true,
        .player => |seat| viewer != null and viewer.? == seat,
        .omniscient => false,
    };
}

test "private hole-card events are isolated" {
    const event = Event{
        .game_id = 1,
        .hand_id = 2,
        .sequence = 3,
        .actor = 1,
        .channel = .{ .player = 1 },
        .payload = .{ .hole_card_dealt = .{
            .card = Card.fromIndexUnchecked(51),
            .ordinal = 0,
        } },
    };
    try std.testing.expect(visibleTo(event, 1));
    try std.testing.expect(!visibleTo(event, 0));
    try std.testing.expect(!visibleTo(event, null));
}
