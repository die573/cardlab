const std = @import("std");
const Card = @import("../card.zig").Card;
const CardMask = @import("../card_mask.zig").CardMask;
const calculation = @import("../calculation.zig");
const evaluator = @import("evaluator.zig");
const range_mod = @import("range.zig");

pub const Draws = struct {
    flush_draw: bool = false,
    open_ended_straight_draw: bool = false,
    gutshot_straight_draw: bool = false,
    overcards: u2 = 0,
};

pub const Situation = struct {
    pot: u64,
    hero_stack: u64,
    opponent_stack: u64,
    amount_to_call: u64,

    pub fn effectiveStack(self: Situation) u64 {
        return @min(self.hero_stack, self.opponent_stack);
    }

    pub fn stackToPotRatio(self: Situation) ?f64 {
        if (self.pot == 0) return null;
        return @as(f64, @floatFromInt(self.effectiveStack())) /
            @as(f64, @floatFromInt(self.pot));
    }

    pub fn potOdds(self: Situation) f64 {
        if (self.amount_to_call == 0) return 0.0;
        return @as(f64, @floatFromInt(self.amount_to_call)) /
            @as(f64, @floatFromInt(self.pot + self.amount_to_call));
    }

    pub fn requiredEquity(self: Situation) f64 {
        return self.potOdds();
    }
};

pub const MadeHand = struct {
    value: evaluator.HandValue,
    category: evaluator.Category,
    cards: [5]Card,
};

pub const ModelAssumptions = struct {
    equity_when_called: f64,
    opponent_fold_frequency: f64,
    opponent_raise_frequency: f64 = 0.0,
    extra_loss_when_raised: f64 = 0.0,
};

pub const ActionEv = struct {
    action: ActionKind,
    amount: u64,
    ev: f64,
    calculation_type: calculation.CalculationType,
    assumptions: ?ModelAssumptions,
};

pub const ActionKind = enum { fold, check, call, bet, raise };

pub fn madeHand(hole: [2]Card, board: []const Card) !?MadeHand {
    if (board.len < 3 or board.len > 5) return null;
    var available: [7]Card = undefined;
    available[0] = hole[0];
    available[1] = hole[1];
    for (board, 0..) |card, index| available[index + 2] = card;
    _ = CardMask.fromCards(available[0 .. board.len + 2]) catch return error.DuplicateCard;

    if (board.len == 3) {
        const five = available[0..5].*;
        const value = try evaluator.evaluate5(five);
        return .{ .value = value, .category = evaluator.categoryOf(value), .cards = five };
    }

    if (board.len == 4) {
        var best_value: evaluator.HandValue = 0;
        var best_cards: [5]Card = undefined;
        for (0..6) |excluded| {
            var candidate: [5]Card = undefined;
            var output: usize = 0;
            for (available[0..6], 0..) |card, index| {
                if (index == excluded) continue;
                candidate[output] = card;
                output += 1;
            }
            const value = try evaluator.evaluate5(candidate);
            if (value > best_value) {
                best_value = value;
                best_cards = candidate;
            }
        }
        return .{ .value = best_value, .category = evaluator.categoryOf(best_value), .cards = best_cards };
    }

    const best = try evaluator.evaluate7Best(available);
    return .{ .value = best.value, .category = best.category(), .cards = best.cards };
}

pub fn possibleDraws(hole: [2]Card, board: []const Card) !Draws {
    if (board.len < 3 or board.len >= 5) return .{};
    var known = CardMask.empty;
    try known.insert(hole[0]);
    try known.insert(hole[1]);
    for (board) |card| try known.insert(card);

    var suit_counts = [_]u4{0} ** 4;
    var rank_present = [_]bool{false} ** 13;
    var iterator = known.iterator();
    while (iterator.next()) |card| {
        suit_counts[@intFromEnum(card.suit())] += 1;
        rank_present[@intFromEnum(card.rank())] = true;
    }

    var result = Draws{};
    for (suit_counts) |count| if (count == 4) {
        result.flush_draw = true;
    };

    // Ace also participates below deuce for wheel windows.
    var extended = [_]bool{false} ** 14;
    for (rank_present, 0..) |present, index| extended[index + 1] = present;
    extended[0] = rank_present[12];
    for (0..10) |start| {
        var present_count: u3 = 0;
        var missing_offset: u3 = 0;
        for (0..5) |offset| {
            if (extended[start + offset]) present_count += 1 else missing_offset = @intCast(offset);
        }
        if (present_count == 4) {
            if (missing_offset == 0 or missing_offset == 4)
                result.open_ended_straight_draw = true
            else
                result.gutshot_straight_draw = true;
        }
    }

    var highest_board_rank: u4 = 0;
    for (board) |card| highest_board_rank = @max(highest_board_rank, @intFromEnum(card.rank()));
    for (hole) |card| {
        if (@intFromEnum(card.rank()) > highest_board_rank) result.overcards += 1;
    }
    return result;
}

pub fn blockerCount(hole: [2]Card, opponent_range: *const range_mod.Range) u11 {
    const hole_mask = CardMask.fromCard(hole[0]).unionWith(CardMask.fromCard(hole[1]));
    return opponent_range.comboCount() - opponent_range.filtered(hole_mask).comboCount();
}

pub fn foldEv() ActionEv {
    return .{ .action = .fold, .amount = 0, .ev = 0.0, .calculation_type = .exact, .assumptions = null };
}

pub fn checkEv(equity: f64, pot: u64) ActionEv {
    return .{
        .action = .check,
        .amount = 0,
        .ev = equity * @as(f64, @floatFromInt(pot)),
        .calculation_type = .model_estimate,
        .assumptions = .{ .equity_when_called = equity, .opponent_fold_frequency = 0.0 },
    };
}

pub fn callEv(pot: u64, amount_to_call: u64, equity: f64) ActionEv {
    const final_pot: f64 = @floatFromInt(pot + amount_to_call);
    const cost: f64 = @floatFromInt(amount_to_call);
    return .{
        .action = .call,
        .amount = amount_to_call,
        .ev = equity * final_pot - cost,
        .calculation_type = .model_estimate,
        .assumptions = .{ .equity_when_called = equity, .opponent_fold_frequency = 0.0 },
    };
}

pub fn wagerEv(action: ActionKind, pot: u64, amount: u64, assumptions: ModelAssumptions) !ActionEv {
    if (action != .bet and action != .raise) return error.InvalidAction;
    if (assumptions.equity_when_called < 0.0 or assumptions.equity_when_called > 1.0 or
        assumptions.opponent_fold_frequency < 0.0 or assumptions.opponent_fold_frequency > 1.0 or
        assumptions.opponent_raise_frequency < 0.0 or assumptions.opponent_raise_frequency > 1.0 or
        assumptions.opponent_fold_frequency + assumptions.opponent_raise_frequency > 1.0)
        return error.InvalidAssumption;

    const pot_float: f64 = @floatFromInt(pot);
    const amount_float: f64 = @floatFromInt(amount);
    const call_frequency = 1.0 - assumptions.opponent_fold_frequency - assumptions.opponent_raise_frequency;
    const called_ev = assumptions.equity_when_called * (pot_float + amount_float) -
        (1.0 - assumptions.equity_when_called) * amount_float;
    const ev = assumptions.opponent_fold_frequency * pot_float +
        call_frequency * called_ev -
        assumptions.opponent_raise_frequency * assumptions.extra_loss_when_raised;
    return .{
        .action = action,
        .amount = amount,
        .ev = ev,
        .calculation_type = .model_estimate,
        .assumptions = assumptions,
    };
}

test "situation metrics use effective stack and call-inclusive pot odds" {
    const situation = Situation{ .pot = 100, .hero_stack = 400, .opponent_stack = 250, .amount_to_call = 50 };
    try std.testing.expectEqual(@as(u64, 250), situation.effectiveStack());
    try std.testing.expectApproxEqAbs(@as(f64, 2.5), situation.stackToPotRatio().?, 0.000001);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0 / 3.0), situation.potOdds(), 0.000001);
}

test "made hand and draw analysis use only current cards" {
    const hole = [2]Card{ try Card.parse("As"), try Card.parse("Ks") };
    const flop = [_]Card{ try Card.parse("Qs"), try Card.parse("Js"), try Card.parse("2d") };
    const made = (try madeHand(hole, &flop)).?;
    try std.testing.expectEqual(evaluator.Category.high_card, made.category);
    const draws = try possibleDraws(hole, &flop);
    try std.testing.expect(draws.flush_draw);
    try std.testing.expect(draws.open_ended_straight_draw);
}

test "model EV is always explicitly labelled and carries assumptions" {
    const assumptions = ModelAssumptions{ .equity_when_called = 0.55, .opponent_fold_frequency = 0.4 };
    const result = try wagerEv(.bet, 100, 75, assumptions);
    try std.testing.expectEqual(calculation.CalculationType.model_estimate, result.calculation_type);
    try std.testing.expect(result.assumptions != null);
    try std.testing.expect(result.ev > 0.0);
}
