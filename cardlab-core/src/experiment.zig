const std = @import("std");
const bj_rules = @import("blackjack/rules.zig");

pub const Kind = enum { poker_equity, blackjack_action, blackjack_rules };
pub const BlackjackAction = enum { hit, stand, double, split, surrender };
pub const Policy = enum { passive, aggressive, basic, random };

pub const PokerEquity = struct {
    hero: []const u8 = "",
    board: []const u8 = "",
    opponent_range: []const u8 = "random",
    opponents: u8 = 1,
    exact_threshold: u64 = 1_000_000,
};

pub const BlackjackActionExperiment = struct {
    action: BlackjackAction = .stand,
    continuation_policy: Policy = .basic,
    rules: bj_rules.BlackjackRules = .{},
};

pub const BlackjackRulesExperiment = struct {
    policy: Policy = .basic,
    first: bj_rules.BlackjackRules = .{},
    second: bj_rules.BlackjackRules = .{ .dealer_soft_17 = .hit },
};

pub const Data = union(Kind) {
    poker_equity: PokerEquity,
    blackjack_action: BlackjackActionExperiment,
    blackjack_rules: BlackjackRulesExperiment,
};

pub const Experiment = struct {
    version: u16 = 1,
    name: []const u8 = "",
    seed: u64 = 0,
    trials: u64 = 100_000,
    data: Data,
};

pub const ParseError = error{ InvalidLine, InvalidValue, UnknownKey, MissingType, UnsupportedVersion };

/// Allocation-free TOML subset accepted by CardLab native and WASM hosts:
/// one `key = value` per line, `#` comments, quoted strings without escapes,
/// booleans and decimal integers. Section headings are accepted and ignored.
/// Common keys: version, type, name, seed, trials. Poker keys: hero, board,
/// opponent_range, opponents, exact_threshold. Blackjack-action keys: action,
/// continuation_policy, decks, dealer_hits_soft_17. Blackjack-rules keys:
/// policy, first_decks, second_decks, first_h17, second_h17.
pub fn parse(source: []const u8) ParseError!Experiment {
    var common = Common{};
    var poker = PokerEquity{};
    var action = BlackjackActionExperiment{};
    var rules = BlackjackRulesExperiment{};
    var lines = std.mem.splitScalar(u8, source, '\n');
    while (lines.next()) |raw_line| {
        const without_comment = if (std.mem.indexOfScalar(u8, raw_line, '#')) |i| raw_line[0..i] else raw_line;
        const line = std.mem.trim(u8, without_comment, " \t\r");
        if (line.len == 0) continue;
        if (line[0] == '[' and line[line.len - 1] == ']') continue;
        const equals = std.mem.indexOfScalar(u8, line, '=') orelse return error.InvalidLine;
        const key = std.mem.trim(u8, line[0..equals], " \t");
        const raw_value = std.mem.trim(u8, line[equals + 1 ..], " \t");
        if (key.len == 0 or raw_value.len == 0) return error.InvalidLine;
        if (std.mem.eql(u8, key, "version")) common.version = try integer(u16, raw_value) else if (std.mem.eql(u8, key, "type")) common.kind = parseKind(try string(raw_value)) orelse return error.InvalidValue else if (std.mem.eql(u8, key, "name")) common.name = try string(raw_value) else if (std.mem.eql(u8, key, "seed")) common.seed = try integer(u64, raw_value) else if (std.mem.eql(u8, key, "trials")) common.trials = try integer(u64, raw_value) else if (std.mem.eql(u8, key, "hero")) poker.hero = try string(raw_value) else if (std.mem.eql(u8, key, "board")) poker.board = try string(raw_value) else if (std.mem.eql(u8, key, "opponent_range")) poker.opponent_range = try string(raw_value) else if (std.mem.eql(u8, key, "opponents")) poker.opponents = try integer(u8, raw_value) else if (std.mem.eql(u8, key, "exact_threshold")) poker.exact_threshold = try integer(u64, raw_value) else if (std.mem.eql(u8, key, "action")) action.action = parseEnum(BlackjackAction, try string(raw_value)) orelse return error.InvalidValue else if (std.mem.eql(u8, key, "continuation_policy")) action.continuation_policy = parseEnum(Policy, try string(raw_value)) orelse return error.InvalidValue else if (std.mem.eql(u8, key, "decks")) action.rules.decks = try integer(u8, raw_value) else if (std.mem.eql(u8, key, "dealer_hits_soft_17")) action.rules.dealer_soft_17 = if (try boolean(raw_value)) .hit else .stand else if (std.mem.eql(u8, key, "policy")) rules.policy = parseEnum(Policy, try string(raw_value)) orelse return error.InvalidValue else if (std.mem.eql(u8, key, "first_decks")) rules.first.decks = try integer(u8, raw_value) else if (std.mem.eql(u8, key, "second_decks")) rules.second.decks = try integer(u8, raw_value) else if (std.mem.eql(u8, key, "first_h17")) rules.first.dealer_soft_17 = if (try boolean(raw_value)) .hit else .stand else if (std.mem.eql(u8, key, "second_h17")) rules.second.dealer_soft_17 = if (try boolean(raw_value)) .hit else .stand else return error.UnknownKey;
    }
    if (common.version != 1) return error.UnsupportedVersion;
    const kind = common.kind orelse return error.MissingType;
    if (common.trials == 0) return error.InvalidValue;
    return .{
        .version = common.version,
        .name = common.name,
        .seed = common.seed,
        .trials = common.trials,
        .data = switch (kind) {
            .poker_equity => .{ .poker_equity = poker },
            .blackjack_action => .{ .blackjack_action = action },
            .blackjack_rules => .{ .blackjack_rules = rules },
        },
    };
}

const Common = struct { version: u16 = 1, kind: ?Kind = null, name: []const u8 = "", seed: u64 = 0, trials: u64 = 100_000 };

fn string(raw: []const u8) ParseError![]const u8 {
    if (raw.len < 2 or raw[0] != '"' or raw[raw.len - 1] != '"') return error.InvalidValue;
    const value = raw[1 .. raw.len - 1];
    if (std.mem.indexOfScalar(u8, value, '"') != null or std.mem.indexOfScalar(u8, value, '\\') != null) return error.InvalidValue;
    return value;
}

fn integer(comptime T: type, raw: []const u8) ParseError!T {
    return std.fmt.parseInt(T, raw, 10) catch error.InvalidValue;
}
fn boolean(raw: []const u8) ParseError!bool {
    if (std.mem.eql(u8, raw, "true")) return true;
    if (std.mem.eql(u8, raw, "false")) return false;
    return error.InvalidValue;
}
fn parseKind(value: []const u8) ?Kind {
    return parseEnum(Kind, value);
}
fn parseEnum(comptime T: type, value: []const u8) ?T {
    inline for (@typeInfo(T).@"enum".fields) |field| if (std.mem.eql(u8, value, field.name)) return @enumFromInt(field.value);
    return null;
}

test "allocation-free parser reads poker equity TOML" {
    const config = try parse(
        \\version = 1
        \\type = "poker_equity"
        \\name = "aces versus queens"
        \\seed = 9384729847
        \\trials = 250000
        \\hero = "As Ah"
        \\board = "2c 7d 9h"
        \\opponent_range = "QQ+"
        \\opponents = 1
        \\exact_threshold = 500000
    );
    try std.testing.expectEqual(Kind.poker_equity, std.meta.activeTag(config.data));
    try std.testing.expectEqual(@as(u64, 9_384_729_847), config.seed);
    try std.testing.expectEqualStrings("As Ah", config.data.poker_equity.hero);
}

test "parser reads action and rules experiments" {
    const action = try parse(
        \\type = "blackjack_action"
        \\seed = 7
        \\trials = 1000
        \\action = "double"
        \\continuation_policy = "basic"
        \\decks = 6
        \\dealer_hits_soft_17 = true
    );
    try std.testing.expectEqual(BlackjackAction.double, action.data.blackjack_action.action);
    try std.testing.expectEqual(bj_rules.DealerSoft17.hit, action.data.blackjack_action.rules.dealer_soft_17);
    const comparison = try parse(
        \\type = "blackjack_rules"
        \\trials = 100
        \\policy = "passive"
        \\first_decks = 1
        \\second_decks = 8
        \\first_h17 = false
        \\second_h17 = true
    );
    try std.testing.expectEqual(@as(u8, 8), comparison.data.blackjack_rules.second.decks);
    try std.testing.expectEqual(bj_rules.DealerSoft17.hit, comparison.data.blackjack_rules.second.dealer_soft_17);
}

test "parser rejects unknown keys malformed values and missing type" {
    try std.testing.expectError(error.UnknownKey, parse("type = \"poker_equity\"\nwat = 1"));
    try std.testing.expectError(error.InvalidValue, parse("type = poker_equity"));
    try std.testing.expectError(error.MissingType, parse("seed = 1"));
}
