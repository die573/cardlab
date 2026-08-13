const std = @import("std");
const Card = @import("card.zig").Card;
const calculation = @import("calculation.zig");
const poker = @import("poker/state.zig");
const observation = @import("poker/observation.zig");
const bj = @import("blackjack/root.zig");

pub const Mode = enum { BEGINNER, INTERMEDIATE, ADVANCED, EXAM };
pub const DecisionPhase = enum { before_action, after_action };

pub const AssistanceRules = struct {
    explanation_before_action: bool,
    metrics_before_action: bool,
    recommendation_before_action: bool,
    review_after_action: bool = true,
};

pub fn assistance(mode: Mode) AssistanceRules {
    return switch (mode) {
        .BEGINNER => .{ .explanation_before_action = true, .metrics_before_action = true, .recommendation_before_action = true },
        .INTERMEDIATE => .{ .explanation_before_action = false, .metrics_before_action = true, .recommendation_before_action = true },
        .ADVANCED => .{ .explanation_before_action = false, .metrics_before_action = true, .recommendation_before_action = false },
        .EXAM => .{ .explanation_before_action = false, .metrics_before_action = false, .recommendation_before_action = false },
    };
}

/// Every analysis metric can be disabled independently by the learner. Game
/// facts such as visible cards, stacks and pot are part of the snapshot rather
/// than this optional analysis overlay.
pub const MetricVisibility = packed struct(u16) {
    best_hand: bool = true,
    draws: bool = true,
    equity: bool = true,
    pot_odds: bool = true,
    required_equity: bool = true,
    spr: bool = true,
    opponent_range: bool = true,
    combination_count: bool = true,
    blockers: bool = true,
    action_ev: bool = true,
    ai_action_distribution: bool = true,
    _padding: u5 = 0,

    pub const all = MetricVisibility{};
    pub const none = MetricVisibility{
        .best_hand = false,
        .draws = false,
        .equity = false,
        .pot_odds = false,
        .required_equity = false,
        .spr = false,
        .opponent_range = false,
        .combination_count = false,
        .blockers = false,
        .action_ev = false,
        .ai_action_distribution = false,
    };

    pub fn intersect(self: MetricVisibility, other: MetricVisibility) MetricVisibility {
        return @bitCast(@as(u16, @bitCast(self)) & @as(u16, @bitCast(other)));
    }
};

pub fn visibleMetrics(mode: Mode, requested: MetricVisibility, phase: DecisionPhase) MetricVisibility {
    if (phase == .after_action) return requested;
    if (!assistance(mode).metrics_before_action) return .none;
    var allowed = MetricVisibility.all;
    switch (mode) {
        .BEGINNER => {},
        .INTERMEDIATE => {
            allowed.draws = false;
            allowed.opponent_range = false;
            allowed.blockers = false;
            allowed.action_ev = false;
            allowed.ai_action_distribution = false;
        },
        .ADVANCED => {
            // Metrics may remain visible, but recommendation-bearing outputs do not.
            allowed.action_ev = false;
            allowed.ai_action_distribution = false;
        },
        .EXAM => return .none,
    }
    return requested.intersect(allowed);
}

pub const PokerDecisionSnapshot = struct {
    game_id: u64,
    hand_id: u64,
    viewer: u8,
    visibility_policy: observation.VisibilityPolicy,
    player_count: u8,
    button: u8,
    street: poker.Street,
    actor: ?u8,
    board: [5]?Card,
    players: [poker.MAX_PLAYERS]observation.ObservedPlayer,
    pot: u64,
    legal: poker.LegalActions,

    /// Captures by value. The API accepts an observation, never TrueGameState,
    /// Deck or RNG, so undealt cards cannot enter a review through this path.
    pub fn capture(source: *const observation.PlayerObservation) PokerDecisionSnapshot {
        return .{
            .game_id = source.game_id,
            .hand_id = source.hand_id,
            .viewer = source.viewer,
            .visibility_policy = source.policy,
            .player_count = source.player_count,
            .button = source.button,
            .street = source.street,
            .actor = source.actor,
            .board = source.board,
            .players = source.players,
            .pot = source.pot,
            .legal = source.legal,
        };
    }
};

pub const MAX_EXPLANATION_BYTES: usize = 512;
pub const Explanation = struct {
    bytes: [MAX_EXPLANATION_BYTES]u8 = [_]u8{0} ** MAX_EXPLANATION_BYTES,
    len: u16 = 0,

    pub fn init(text: []const u8) error{ExplanationTooLong}!Explanation {
        if (text.len > MAX_EXPLANATION_BYTES) return error.ExplanationTooLong;
        var result = Explanation{ .len = @intCast(text.len) };
        @memcpy(result.bytes[0..text.len], text);
        return result;
    }

    pub fn slice(self: *const Explanation) []const u8 {
        return self.bytes[0..self.len];
    }
};

pub const PokerDecisionReview = struct {
    mode: Mode,
    original: PokerDecisionSnapshot,
    chosen_action: poker.Action,
    reference_action: poker.Action,
    chosen_action_ev: f64,
    best_action_ev: f64,
    estimated_ev_lost: f64,
    explanation: Explanation,
    calculation_type: calculation.CalculationType,

    pub fn init(
        mode: Mode,
        original: PokerDecisionSnapshot,
        chosen_action: poker.Action,
        reference_action: poker.Action,
        chosen_action_ev: f64,
        best_action_ev: f64,
        explanation_text: []const u8,
        calculation_type: calculation.CalculationType,
    ) error{ExplanationTooLong}!PokerDecisionReview {
        return .{
            .mode = mode,
            .original = original,
            .chosen_action = chosen_action,
            .reference_action = reference_action,
            .chosen_action_ev = chosen_action_ev,
            .best_action_ev = best_action_ev,
            .estimated_ev_lost = @max(0.0, best_action_ev - chosen_action_ev),
            .explanation = try Explanation.init(explanation_text),
            .calculation_type = calculation_type,
        };
    }
};

/// Blackjack's optional training snapshot deliberately accepts only the visible
/// player hand, dealer up-card and legal actions—not Round or Shoe.
pub const BlackjackDecisionSnapshot = struct {
    player_cards: [bj.hand.MAX_CARDS]?Card = [_]?Card{null} ** bj.hand.MAX_CARDS,
    player_count: u8,
    dealer_up: Card,
    legal: bj.engine.LegalActions,
    wager: i64,

    pub fn capture(player: *const bj.Hand, dealer_up: Card, legal: bj.engine.LegalActions) BlackjackDecisionSnapshot {
        var result = BlackjackDecisionSnapshot{ .player_count = player.count, .dealer_up = dealer_up, .legal = legal, .wager = player.wager };
        for (player.cards[0..player.count], 0..) |card, index| result.player_cards[index] = card;
        return result;
    }
};

pub const BlackjackDecisionReview = struct {
    mode: Mode,
    original: BlackjackDecisionSnapshot,
    chosen_action: bj.Action,
    reference_action: bj.Action,
    chosen_action_ev: f64,
    best_action_ev: f64,
    estimated_ev_lost: f64,
    explanation: Explanation,
    calculation_type: calculation.CalculationType,

    pub fn init(mode: Mode, original: BlackjackDecisionSnapshot, chosen: bj.Action, reference: bj.Action, chosen_ev: f64, best_ev: f64, text: []const u8, calculation_type: calculation.CalculationType) error{ExplanationTooLong}!BlackjackDecisionReview {
        return .{
            .mode = mode,
            .original = original,
            .chosen_action = chosen,
            .reference_action = reference,
            .chosen_action_ev = chosen_ev,
            .best_action_ev = best_ev,
            .estimated_ev_lost = @max(0.0, best_ev - chosen_ev),
            .explanation = try Explanation.init(text),
            .calculation_type = calculation_type,
        };
    }
};

fn testObservation() observation.PlayerObservation {
    var result: observation.PlayerObservation = .{
        .game_id = 9,
        .hand_id = 12,
        .viewer = 0,
        .policy = .player_view,
        .player_count = 2,
        .button = 0,
        .street = .preflop,
        .actor = 0,
        .pot = 15,
        .legal = .{ .fold = true, .call = true, .raise = true, .amount_to_call = 5, .min_raise_to = 20, .max_to = 100 },
    };
    for (0..poker.MAX_PLAYERS) |seat| result.players[seat] = .{ .stack = if (seat < 2) 100 else 0, .committed_street = 0, .committed_total = 0, .status = if (seat < 2) .active else .folded };
    result.players[0].hole = .{ Card.parse("As") catch unreachable, Card.parse("Kh") catch unreachable };
    return result;
}

test "training modes enforce assistance and reveal timing" {
    try std.testing.expect(assistance(.BEGINNER).explanation_before_action);
    try std.testing.expect(assistance(.INTERMEDIATE).metrics_before_action);
    try std.testing.expect(!assistance(.ADVANCED).recommendation_before_action);
    try std.testing.expect(!assistance(.EXAM).metrics_before_action);
    try std.testing.expectEqual(@as(u16, 0), @as(u16, @bitCast(visibleMetrics(.EXAM, .all, .before_action))));
    try std.testing.expect(visibleMetrics(.EXAM, .all, .after_action).equity);
    try std.testing.expect(!visibleMetrics(.ADVANCED, .all, .before_action).action_ev);
}

test "retrospective poker review cannot acquire future cards" {
    var visible = testObservation();
    const snapshot = PokerDecisionSnapshot.capture(&visible);
    // Simulate the host later observing a flop. The owned decision snapshot stays preflop.
    visible.board[0] = Card.parse("Qc") catch unreachable;
    visible.board[1] = Card.parse("Jd") catch unreachable;
    visible.board[2] = Card.parse("Th") catch unreachable;
    try std.testing.expect(snapshot.board[0] == null);
    try std.testing.expect(snapshot.players[1].hole[0] == null);
    try std.testing.expect(!@hasField(PokerDecisionSnapshot, "deck"));
    try std.testing.expect(!@hasField(PokerDecisionSnapshot, "rng"));
    try std.testing.expect(!@hasField(PokerDecisionSnapshot, "future_cards"));
    const review = try PokerDecisionReview.init(.ADVANCED, snapshot, .call, .{ .raise_to = 30 }, -2.0, 1.5, "The range and pot odds favor raising.", .model_estimate);
    try std.testing.expectApproxEqAbs(@as(f64, 3.5), review.estimated_ev_lost, 1e-12);
    try std.testing.expect(review.original.board[0] == null);
    try std.testing.expectEqualStrings("The range and pot odds favor raising.", review.explanation.slice());
}

test "blackjack snapshot excludes dealer hole and shoe" {
    var hand = bj.Hand{ .wager = 10 };
    try hand.add(try Card.parse("As"));
    try hand.add(try Card.parse("7h"));
    const snapshot = BlackjackDecisionSnapshot.capture(&hand, try Card.parse("6c"), .{ .hit = true, .stand = true });
    try std.testing.expectEqual(@as(u8, 2), snapshot.player_count);
    try std.testing.expect(!@hasField(BlackjackDecisionSnapshot, "dealer_hole"));
    try std.testing.expect(!@hasField(BlackjackDecisionSnapshot, "shoe"));
    const review = try BlackjackDecisionReview.init(.EXAM, snapshot, .stand, .hit, 0.1, 0.4, "Hitting has the greater composition-aware EV.", .enumerated);
    try std.testing.expectApproxEqAbs(@as(f64, 0.3), review.estimated_ev_lost, 1e-12);
}
