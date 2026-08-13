const std = @import("std");
const rng_mod = @import("rng.zig");
const events = @import("poker/events.zig");
const poker = @import("poker/state.zig");
const replay_mod = @import("poker/replay.zig");

pub const hash_algorithm = "cardlab-logical-fnv1a64-v1";
const fnv_offset: u64 = 0xcbf29ce484222325;
const fnv_prime: u64 = 0x100000001b3;

/// Padding-independent FNV-1a writer. Integers are serialized little-endian,
/// optionals receive an explicit presence byte, and enum/union tags use fixed
/// protocol identifiers below rather than in-memory representations.
const HashWriter = struct {
    value: u64 = fnv_offset,
    fn byte(self: *HashWriter, input: u8) void {
        self.value = (self.value ^ input) *% fnv_prime;
    }
    fn bytes(self: *HashWriter, input: []const u8) void {
        for (input) |input_byte| self.byte(input_byte);
    }
    fn string(self: *HashWriter, input: []const u8) void {
        self.integer(u32, @intCast(input.len));
        self.bytes(input);
    }
    fn integer(self: *HashWriter, comptime T: type, input: T) void {
        const U = std.meta.Int(.unsigned, @bitSizeOf(T));
        var value: U = @bitCast(input);
        for (0..@sizeOf(T)) |_| {
            self.byte(@truncate(value));
            value >>= 8;
        }
    }
    fn optionalSeat(self: *HashWriter, seat: ?u8) void {
        if (seat) |value| {
            self.byte(1);
            self.byte(value);
        } else self.byte(0);
    }
};

pub fn hashEvents(log: *const events.EventLog) u64 {
    var hash = HashWriter{};
    hash.string("cardlab-event-hash-v1");
    hash.integer(u16, log.len);
    for (log.slice()) |event| hashEvent(&hash, event);
    return hash.value;
}

pub fn hashLogicalState(state: *const poker.State) u64 {
    var hash = HashWriter{};
    hash.string("cardlab-state-hash-v1");
    const config = state.config;
    hash.integer(u64, config.game_id);
    hash.integer(u64, config.hand_id);
    hash.byte(config.player_count);
    hash.byte(config.button);
    hash.integer(u64, config.small_blind);
    hash.integer(u64, config.big_blind);
    hash.integer(u64, config.ante);
    for (0..config.player_count) |seat| hash.integer(u64, config.stacks[seat]);
    hash.string(rng_mod.algorithm);
    hash.integer(u64, state.rng.original_seed);
    hash.integer(u64, state.rng.state);
    hash.byte(state.deck.cursor);
    for (state.deck.cards) |card| hash.byte(card.value);
    for (0..config.player_count) |seat| {
        const player = state.players[seat];
        hash.integer(u64, player.starting_stack);
        hash.integer(u64, player.stack);
        hash.integer(u64, player.committed_street);
        hash.integer(u64, player.committed_total);
        hash.byte(statusId(player.status));
        hash.byte(player.hole_count);
        for (0..player.hole_count) |index| hash.byte(player.hole[index].value);
        hash.byte(@intFromBool(player.can_raise));
    }
    hash.byte(streetId(state.street));
    hash.optionalSeat(state.actor);
    hash.byte(state.small_blind_seat);
    hash.byte(state.big_blind_seat);
    hash.integer(u64, state.current_bet);
    hash.integer(u64, state.min_raise);
    hash.integer(u16, state.pending_mask);
    hash.byte(state.board_count);
    for (0..state.board_count) |index| hash.byte(state.board[index].value);
    hash.byte(state.pot_count);
    for (0..state.pot_count) |index| {
        hash.integer(u64, state.pots[index].amount);
        hash.integer(u16, state.pots[index].eligible_mask);
    }
    return hash.value;
}

fn hashEvent(hash: *HashWriter, event: events.Event) void {
    hash.integer(u64, event.game_id);
    hash.integer(u64, event.hand_id);
    hash.integer(u32, event.sequence);
    hash.optionalSeat(event.actor);
    switch (event.channel) {
        .public => hash.byte(0),
        .player => |seat| {
            hash.byte(1);
            hash.byte(seat);
        },
        .omniscient => hash.byte(2),
    }
    hash.byte(kindId(std.meta.activeTag(event.payload)));
    switch (event.payload) {
        .hand_started => |p| {
            hash.byte(p.player_count);
            hash.integer(u64, p.seed);
        },
        .button_assigned => |p| hash.byte(p.seat),
        .blind_posted => |p| {
            hash.integer(u64, p.amount);
            hash.byte(@intFromBool(p.big));
        },
        .ante_posted => |p| hash.integer(u64, p.amount),
        .hole_card_dealt => |p| {
            hash.byte(p.card.value);
            hash.byte(p.ordinal);
        },
        .card_burned => |p| hash.byte(p.card.value),
        .player_checked, .player_folded, .showdown_started, .hand_finished => {},
        .player_called => |p| hash.integer(u64, p.amount),
        .player_bet => |p| hash.integer(u64, p.amount),
        .uncalled_bet_returned => |p| hash.integer(u64, p.amount),
        .player_raised => |p| {
            hash.integer(u64, p.from);
            hash.integer(u64, p.to);
            hash.byte(@intFromBool(p.full_raise));
        },
        .player_all_in => |p| {
            hash.integer(u64, p.amount);
            hash.integer(u64, p.to);
            hash.byte(@intFromBool(p.full_raise));
        },
        .street_advanced => |p| hash.byte(streetId(p.street)),
        .community_card_dealt => |p| {
            hash.byte(p.card.value);
            hash.byte(p.board_index);
        },
        .hand_revealed => |p| {
            hash.byte(p.first.value);
            hash.byte(p.second.value);
        },
        .pot_created => |p| {
            hash.byte(p.pot_index);
            hash.integer(u64, p.amount);
            hash.integer(u16, p.eligible_mask);
        },
        .pot_awarded => |p| {
            hash.byte(p.pot_index);
            hash.integer(u64, p.amount);
        },
    }
}

fn kindId(kind: events.Kind) u8 {
    return switch (kind) {
        .hand_started => 1,
        .button_assigned => 2,
        .blind_posted => 3,
        .ante_posted => 4,
        .hole_card_dealt => 5,
        .card_burned => 6,
        .player_checked => 7,
        .player_called => 8,
        .player_bet => 9,
        .player_raised => 10,
        .player_folded => 11,
        .player_all_in => 12,
        .uncalled_bet_returned => 13,
        .street_advanced => 14,
        .community_card_dealt => 15,
        .showdown_started => 16,
        .hand_revealed => 17,
        .pot_created => 18,
        .pot_awarded => 19,
        .hand_finished => 20,
    };
}
fn streetId(street: events.Street) u8 {
    return switch (street) {
        .preflop => 1,
        .flop => 2,
        .turn => 3,
        .river => 4,
        .showdown => 5,
        .finished => 6,
    };
}
fn statusId(status: poker.PlayerStatus) u8 {
    return switch (status) {
        .active => 1,
        .folded => 2,
        .all_in => 3,
    };
}

pub const Command = struct { seat: u8, action: poker.Action };
pub const GoldenScenario = struct {
    name: []const u8,
    config: poker.Config,
    rng_algorithm: []const u8,
    seed: u64,
    commands: []const Command,
    expected_event_hash: u64,
    expected_final_state_hash: u64,
};

const golden_stacks = blk: {
    var stacks = [_]u64{0} ** poker.MAX_PLAYERS;
    stacks[0] = 100;
    stacks[1] = 100;
    stacks[2] = 100;
    break :blk stacks;
};
const golden_commands = [_]Command{
    .{ .seat = 0, .action = .{ .raise_to = 20 } },
    .{ .seat = 1, .action = .fold },
    .{ .seat = 2, .action = .fold },
};

pub const holdem_fold_golden = GoldenScenario{
    .name = "holdem-three-handed-raise-fold-fold-v1",
    .config = .{ .game_id = 0x43415244, .hand_id = 1, .player_count = 3, .button = 0, .small_blind = 5, .big_blind = 10, .ante = 1, .stacks = golden_stacks },
    .rng_algorithm = rng_mod.algorithm,
    .seed = 9384729847,
    .commands = &golden_commands,
    .expected_event_hash = 0xb7f29f4a6e3cee8b,
    .expected_final_state_hash = 0x3e3aca14aa1ce877,
};

pub fn runScenario(scenario: GoldenScenario) !poker.State {
    if (!std.mem.eql(u8, scenario.rng_algorithm, rng_mod.algorithm)) return error.RngAlgorithmMismatch;
    var state = try poker.State.init(scenario.config, scenario.seed);
    for (scenario.commands) |command| try state.applyAction(command.seat, command.action);
    return state;
}

pub fn verifyGolden(scenario: GoldenScenario) !void {
    const state = try runScenario(scenario);
    try std.testing.expectEqual(scenario.expected_event_hash, hashEvents(&state.history));
    try std.testing.expectEqual(scenario.expected_final_state_hash, hashLogicalState(&state));
    var replay = replay_mod.Replay.init(scenario.config, state.history);
    while (replay.cursor < replay.history.len) _ = try replay.forward();
    try std.testing.expect(replay.current.finished);
    try std.testing.expectEqual(state.street, replay.current.street);
    for (0..scenario.config.player_count) |seat| try std.testing.expectEqual(state.players[seat].stack, replay.current.players[seat].stack);
    for (0..state.board_count) |index| try std.testing.expectEqual(state.board[index].value, replay.current.board[index].?.value);
}

test "logical hashes ignore padding and are repeatable" {
    const first = try runScenario(holdem_fold_golden);
    const second = try runScenario(holdem_fold_golden);
    try std.testing.expectEqual(hashEvents(&first.history), hashEvents(&second.history));
    try std.testing.expectEqual(hashLogicalState(&first), hashLogicalState(&second));
}

test "native Hold'em golden and replay match" {
    try verifyGolden(holdem_fold_golden);
}
