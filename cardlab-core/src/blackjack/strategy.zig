const std = @import("std");
const rules_mod = @import("rules.zig");
const solver_mod = @import("solver.zig");

pub const DEALER_COLUMNS: usize = 10;
pub const HARD_ROWS: usize = 16; // hard 5 through hard 20
pub const SOFT_ROWS: usize = 8; // A,2 through A,9
pub const PAIR_ROWS: usize = 10; // A,A through T,T

pub const Cell = struct {
    values: solver_mod.ActionValues,
    best_action: solver_mod.Action,
    best_ev: f64,
    best_vs_second_gap: f64,
};

pub const StrategyTable = struct {
    rules: rules_mod.BlackjackRules,
    hard: [HARD_ROWS][DEALER_COLUMNS]Cell,
    soft: [SOFT_ROWS][DEALER_COLUMNS]Cell,
    pairs: [PAIR_ROWS][DEALER_COLUMNS]Cell,
};

pub const Generator = struct {
    solver: solver_mod.Solver,

    pub fn init(allocator: std.mem.Allocator, rules: rules_mod.BlackjackRules) Generator {
        return .{ .solver = solver_mod.Solver.init(allocator, rules) };
    }

    pub fn deinit(self: *Generator) void {
        self.solver.deinit();
    }

    /// Generates a cell from the exact caller-supplied shoe composition.
    pub fn generateCell(self: *Generator, player: solver_mod.SolverHand, dealer_up: solver_mod.RankCount, remaining: solver_mod.ShoeCounts, peeked_no_blackjack: bool) !Cell {
        const values = try self.solver.evaluate(.{ .player = player, .dealer_up = dealer_up, .remaining = remaining, .peeked_no_blackjack = peeked_no_blackjack, .from_split_aces = player.from_split and player.aces > 0 });
        const best = values.best() orelse return error.NoLegalAction;
        return .{ .values = values, .best_action = best.action, .best_ev = best.ev, .best_vs_second_gap = best.gap };
    }

    /// Generates hard, soft and pair tables from the configured rules and a fresh
    /// composition. Nothing is copied from a static basic-strategy chart.
    pub fn generateFreshShoe(self: *Generator) !StrategyTable {
        var table: StrategyTable = undefined;
        table.rules = self.solver.rules;
        for (0..HARD_ROWS) |row| for (0..DEALER_COLUMNS) |column| {
            const hand = hardPrototype(@intCast(row + 5));
            table.hard[row][column] = try self.freshCell(hand, dealerRank(column));
        };
        for (0..SOFT_ROWS) |row| for (0..DEALER_COLUMNS) |column| {
            const other: solver_mod.RankCount = @enumFromInt(row + 1);
            table.soft[row][column] = try self.freshCell(solver_mod.SolverHand.two(.ace, other), dealerRank(column));
        };
        for (0..PAIR_ROWS) |row| for (0..DEALER_COLUMNS) |column| {
            const pair_rank: solver_mod.RankCount = @enumFromInt(row);
            table.pairs[row][column] = try self.freshCell(solver_mod.SolverHand.two(pair_rank, pair_rank), dealerRank(column));
        };
        return table;
    }

    fn freshCell(self: *Generator, player: solver_mod.SolverHand, dealer: solver_mod.RankCount) !Cell {
        var shoe = solver_mod.ShoeCounts.full(self.solver.rules.decks);
        try removeHand(&shoe, player);
        try shoe.remove(dealer);
        return self.generateCell(player, dealer, shoe, self.solver.rules.dealer_peek and (dealer == .ace or dealer == .ten));
    }
};

pub fn hardTotalForRow(row: usize) u8 {
    return @intCast(row + 5);
}
pub fn softOtherRankForRow(row: usize) solver_mod.RankCount {
    return @enumFromInt(row + 1);
}
pub fn pairRankForRow(row: usize) solver_mod.RankCount {
    return @enumFromInt(row);
}
pub fn dealerRank(column: usize) solver_mod.RankCount {
    return if (column == 0) .ace else @enumFromInt(column);
}

fn removeHand(shoe: *solver_mod.ShoeCounts, hand: solver_mod.SolverHand) !void {
    // Prototypes are constructed from rank totals; reconstruct their explicit ranks.
    if (hand.pair) |pair| {
        try shoe.remove(pair);
        try shoe.remove(pair);
        return;
    }
    if (hand.soft() and hand.cards == 2) {
        try shoe.remove(.ace);
        const other_value = hand.hard_total - 1;
        try shoe.remove(@enumFromInt(other_value - 1));
        return;
    }
    const prototype = hardPrototypeRanks(hand.total());
    for (prototype.ranks[0..prototype.count]) |rank| try shoe.remove(rank);
}

const PrototypeRanks = struct { ranks: [3]solver_mod.RankCount, count: u8 };

fn hardPrototype(total: u8) solver_mod.SolverHand {
    const proto = hardPrototypeRanks(total);
    var hand = solver_mod.SolverHand{};
    for (proto.ranks[0..proto.count]) |rank| hand.add(rank);
    if (hand.cards == 2 and proto.ranks[0] == proto.ranks[1]) hand.pair = null; // hard table never offers split
    return hand;
}

fn hardPrototypeRanks(total: u8) PrototypeRanks {
    // Stable physical prototypes; their cards are removed before exact enumeration.
    return switch (total) {
        5 => .{ .ranks = .{ .two, .three, .two }, .count = 2 },
        6 => .{ .ranks = .{ .two, .four, .two }, .count = 2 },
        7 => .{ .ranks = .{ .three, .four, .two }, .count = 2 },
        8 => .{ .ranks = .{ .three, .five, .two }, .count = 2 },
        9 => .{ .ranks = .{ .four, .five, .two }, .count = 2 },
        10 => .{ .ranks = .{ .four, .six, .two }, .count = 2 },
        11 => .{ .ranks = .{ .five, .six, .two }, .count = 2 },
        12...19 => .{ .ranks = .{ .ten, @enumFromInt(total - 11), .two }, .count = 2 },
        20 => .{ .ranks = .{ .ten, .five, .five }, .count = 3 },
        else => unreachable,
    };
}

test "cell stores all EVs and derives best action and gap" {
    var generator = Generator.init(std.testing.allocator, .{ .decks = 1, .surrender = .late });
    defer generator.deinit();
    var counts = solver_mod.ShoeCounts{};
    counts.counts[@intFromEnum(solver_mod.RankCount.ten)] = 1;
    const cell = try generator.generateCell(solver_mod.SolverHand.two(.ten, .eight), .six, counts, false);
    try std.testing.expectEqual(solver_mod.Action.stand, cell.best_action);
    try std.testing.expect(cell.values.stand != null);
    try std.testing.expect(cell.values.surrender != null);
    try std.testing.expect(cell.best_vs_second_gap >= 0);
}

test "generated recommendation changes with H17 versus S17" {
    // Dealer starts A,6. With only a seven left S17 pushes player 17, H17 draws and busts.
    var composition = solver_mod.ShoeCounts{};
    composition.counts[@intFromEnum(solver_mod.RankCount.six)] = 1;
    composition.counts[@intFromEnum(solver_mod.RankCount.seven)] = 1;
    const player = solver_mod.SolverHand.two(.ten, .seven);
    var s17 = Generator.init(std.testing.allocator, .{ .decks = 1, .dealer_soft_17 = .stand, .surrender = .none });
    defer s17.deinit();
    var h17 = Generator.init(std.testing.allocator, .{ .decks = 1, .dealer_soft_17 = .hit, .surrender = .none });
    defer h17.deinit();
    const stand_rules = try s17.generateCell(player, .ace, composition, false);
    const hit_rules = try h17.generateCell(player, .ace, composition, false);
    try std.testing.expect(hit_rules.values.stand.? > stand_rules.values.stand.?);
}
