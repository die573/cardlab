const std = @import("std");
const Card = @import("../card.zig").Card;
const events = @import("events.zig");
const poker = @import("state.zig");

pub const VisibilityPolicy = enum { player_view, scenario_view, training_reveal, omniscient_debug };

pub const ObservedPlayer = struct {
    stack: u64,
    committed_street: u64,
    committed_total: u64,
    status: poker.PlayerStatus,
    hole: [2]?Card = .{ null, null },
};

/// No Deck, RNG state, or undealt-card collection can cross this boundary.
/// Even omniscient debug shows dealt truth only, never future deck order.
pub const PlayerObservation = struct {
    game_id: u64,
    hand_id: u64,
    viewer: u8,
    policy: VisibilityPolicy,
    player_count: u8,
    button: u8,
    street: poker.Street,
    actor: ?u8,
    board: [5]?Card = .{ null, null, null, null, null },
    players: [poker.MAX_PLAYERS]ObservedPlayer = undefined,
    pot: u64,
    legal: poker.LegalActions,
    visible_history: events.EventLog = .{},
};

pub const ObservationError = error{ InvalidViewer, EventCapacityExceeded };

/// scenario_visible_mask is honored only by scenario_view, allowing lesson
/// authors to reveal selected seats without mutating the true state.
pub fn observe(truth: *const poker.State, viewer: u8, policy: VisibilityPolicy, scenario_visible_mask: u16) ObservationError!PlayerObservation {
    if (viewer >= truth.config.player_count) return error.InvalidViewer;
    var result: PlayerObservation = .{
        .game_id = truth.config.game_id,
        .hand_id = truth.config.hand_id,
        .viewer = viewer,
        .policy = policy,
        .player_count = truth.config.player_count,
        .button = truth.config.button,
        .street = truth.street,
        .actor = truth.actor,
        .pot = truth.potTotal(),
        .legal = if (truth.actor != null and truth.actor.? == viewer) truth.legalActions() else .{},
    };
    for (0..5) |index| result.board[index] = if (index < truth.board_count) truth.board[index] else null;
    for (0..poker.MAX_PLAYERS) |seat| {
        const source = truth.players[seat];
        result.players[seat] = .{
            .stack = source.stack,
            .committed_street = source.committed_street,
            .committed_total = source.committed_total,
            .status = source.status,
        };
        const reveal = seat < truth.config.player_count and switch (policy) {
            .player_view => seat == viewer,
            .scenario_view => seat == viewer or (scenario_visible_mask & (@as(u16, 1) << @intCast(seat))) != 0,
            .training_reveal, .omniscient_debug => true,
        };
        if (reveal and source.hole_count == 2) result.players[seat].hole = .{ source.hole[0], source.hole[1] };
    }
    for (truth.history.slice()) |event| {
        const include = switch (policy) {
            .player_view => events.visibleTo(event, viewer),
            .scenario_view => events.visibleTo(event, viewer) or switch (event.channel) {
                .player => |seat| (scenario_visible_mask & (@as(u16, 1) << @intCast(seat))) != 0,
                else => false,
            },
            .training_reveal, .omniscient_debug => true,
        };
        if (include) result.visible_history.append(event) catch return error.EventCapacityExceeded;
    }
    return result;
}

fn testState() !poker.State {
    var config = poker.Config{
        .player_count = 3,
        .button = 0,
        .small_blind = 5,
        .big_blind = 10,
        .stacks = [_]u64{0} ** poker.MAX_PLAYERS,
    };
    config.stacks[0] = 100;
    config.stacks[1] = 100;
    config.stacks[2] = 100;
    return poker.State.init(config, 91);
}

test "player view exposes own cards but neither opponents nor deck" {
    const truth = try testState();
    const view = try observe(&truth, 1, .player_view, 0);
    try std.testing.expect(view.players[1].hole[0] != null);
    try std.testing.expect(view.players[0].hole[0] == null);
    try std.testing.expect(view.players[2].hole[0] == null);
    try std.testing.expect(!@hasField(PlayerObservation, "deck"));
    try std.testing.expect(!@hasField(PlayerObservation, "rng"));
    try std.testing.expect(!@hasField(PlayerObservation, "future_cards"));
    for (view.visible_history.slice()) |event| {
        if (event.payload == .hole_card_dealt) try std.testing.expectEqual(@as(?u8, 1), event.actor);
    }
}

test "scenario visibility is explicit and training reveal is retrospective" {
    const truth = try testState();
    const scenario = try observe(&truth, 0, .scenario_view, @as(u16, 1) << 2);
    try std.testing.expect(scenario.players[0].hole[0] != null);
    try std.testing.expect(scenario.players[1].hole[0] == null);
    try std.testing.expect(scenario.players[2].hole[0] != null);
    const training = try observe(&truth, 0, .training_reveal, 0);
    for (0..3) |seat| try std.testing.expect(training.players[seat].hole[0] != null);
}

test "legal actions are exposed only to current actor" {
    const truth = try testState();
    const actor = truth.currentActor().?;
    const actor_view = try observe(&truth, actor, .player_view, 0);
    try std.testing.expect(actor_view.legal.fold);
    const other = (actor + 1) % truth.config.player_count;
    const other_view = try observe(&truth, other, .player_view, 0);
    try std.testing.expect(!other_view.legal.fold);
    try std.testing.expect(!other_view.legal.call);
}
