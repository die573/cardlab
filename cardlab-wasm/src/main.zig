const std = @import("std");
const cardlab = @import("cardlab-core");

pub const protocol_version = "cardlab-message-v1";
const buffer_capacity = 64 * 1024;
const max_equity_trials: u64 = 2_000_000;
const max_cfr_iterations: u64 = 100_000;
const max_leduc_iterations: u64 = 2_000;
var request_buffer: [buffer_capacity]u8 = undefined;
var response_buffer: [buffer_capacity]u8 = undefined;
var response_length: usize = 0;
var engine_active = false;
var engine_seed: u64 = 0;
var policy_rng = cardlab.Rng.init(0);
var poker_game: ?cardlab.poker.state.State = null;
var blackjack_game: ?cardlab.blackjack.Round = null;

pub export fn alloc(size: usize) ?[*]u8 {
    if (size > request_buffer.len) return null;
    return &request_buffer;
}
pub export fn free(_: [*]u8, _: usize) void {}
pub export fn engine_create(seed: u64) u32 {
    if (engine_active) return 0;
    engine_active = true;
    engine_seed = seed;
    policy_rng = cardlab.Rng.init(seed);
    poker_game = null;
    blackjack_game = null;
    return 1;
}
pub export fn engine_destroy(handle: u32) void {
    if (handle == 1) {
        engine_active = false;
        poker_game = null;
        blackjack_game = null;
    }
}
pub export fn engine_response_ptr() [*]const u8 {
    return &response_buffer;
}
pub export fn engine_response_len() usize {
    return response_length;
}

pub export fn engine_dispatch(handle: u32, request_ptr: [*]const u8, request_len: usize) u32 {
    response_length = 0;
    if (!engine_active or handle != 1) return writeError("invalid_engine", "Engine handle is not active", 1);
    if (request_len > buffer_capacity) return writeError("request_too_large", "Request exceeds 64 KiB", 2);
    dispatch(request_ptr[0..request_len]) catch |err| return writeError(errorCode(err), @errorName(err), 3);
    return 0;
}

fn dispatch(request: []const u8) !void {
    var parts = std.mem.splitScalar(u8, request, '|');
    const version = parts.next() orelse return error.InvalidProtocol;
    const operation = parts.next() orelse return error.InvalidProtocol;
    const payload = parts.next() orelse "";
    if (parts.next() != null or !std.mem.eql(u8, version, protocol_version)) return error.InvalidProtocol;
    if (std.mem.eql(u8, operation, "ping")) return ping();
    if (std.mem.eql(u8, operation, "poker.evaluate")) return pokerEvaluate(payload);
    if (std.mem.eql(u8, operation, "poker.range")) return pokerRange(payload);
    if (std.mem.eql(u8, operation, "poker.equity")) return pokerEquity(payload);
    if (std.mem.eql(u8, operation, "poker.new")) return pokerNew(payload);
    if (std.mem.eql(u8, operation, "poker.state")) return pokerState(payload);
    if (std.mem.eql(u8, operation, "poker.legal")) return pokerLegal();
    if (std.mem.eql(u8, operation, "poker.action")) return pokerAction(payload);
    if (std.mem.eql(u8, operation, "poker.policy")) return pokerPolicy(payload);
    if (std.mem.eql(u8, operation, "poker.history")) return pokerHistory();
    if (std.mem.eql(u8, operation, "poker.replay")) return pokerReplay(payload);
    if (std.mem.eql(u8, operation, "blackjack.new")) return blackjackNew(payload);
    if (std.mem.eql(u8, operation, "blackjack.state")) return blackjackState();
    if (std.mem.eql(u8, operation, "blackjack.legal")) return blackjackLegal();
    if (std.mem.eql(u8, operation, "blackjack.action")) return blackjackAction(payload);
    if (std.mem.eql(u8, operation, "blackjack.solve")) return blackjackSolve(payload);
    if (std.mem.eql(u8, operation, "cfr.kuhn")) return cfrKuhn(payload);
    if (std.mem.eql(u8, operation, "cfr.leduc")) return cfrLeduc(payload);
    if (std.mem.eql(u8, operation, "training.metadata")) return trainingMetadata(payload);
    if (std.mem.eql(u8, operation, "best-hands")) return bestHands();
    return error.UnknownOperation;
}

fn ping() !void {
    try write("{{\"protocol\":\"{s}\",\"ok\":true,\"version\":\"{s}\",\"release_stage\":\"{s}\",\"rng\":\"{s}\",\"seed\":{d},\"limits\":{{\"buffer_bytes\":{d},\"equity_trials\":{d},\"kuhn_iterations\":{d},\"leduc_iterations\":{d}}}}}", .{ protocol_version, cardlab.version.string, cardlab.version.stage, cardlab.rng.algorithm, engine_seed, buffer_capacity, max_equity_trials, max_cfr_iterations, max_leduc_iterations });
}

fn pokerEvaluate(payload: []const u8) !void {
    var cards: [7]cardlab.Card = undefined;
    const count = try parseCardList(payload, &cards);
    const best: cardlab.poker.evaluator.BestHand = switch (count) {
        5 => .{ .value = try cardlab.poker.evaluator.evaluate5(cards[0..5].*), .cards = cards[0..5].* },
        7 => try cardlab.poker.evaluator.evaluate7Best(cards),
        else => return error.InvalidCardCount,
    };
    const info = cardlab.poker.best_hands.info(best.category());
    var out = writer();
    try out.print("{{\"protocol\":\"{s}\",\"ok\":true,\"hand_value\":{d},\"category\":", .{ protocol_version, best.value });
    try jsonString(&out, info.name);
    try out.writeAll(",\"description\":");
    try jsonString(&out, info.description);
    try out.writeAll(",\"best_five\":[");
    for (best.cards, 0..) |card, index| {
        if (index > 0) try out.writeByte(',');
        try jsonCard(&out, card);
    }
    try out.writeAll("]}");
    commit(&out);
}

fn pokerRange(payload: []const u8) !void {
    const range = try cardlab.poker.range.Range.parse(payload);
    var out = writer();
    try out.print("{{\"protocol\":\"{s}\",\"ok\":true,\"notation\":", .{protocol_version});
    try jsonString(&out, payload);
    try out.print(",\"physical_combinations\":{d},\"total_weight\":{d:.6}}}", .{ range.comboCount(), range.totalWeight() });
    commit(&out);
}

fn pokerEquity(payload: []const u8) !void {
    var hero: [7]cardlab.Card = undefined;
    if (try parseCardList(field(payload, "hero") orelse return error.MissingHero, &hero) != 2) return error.InvalidCardCount;
    var board: [7]cardlab.Card = undefined;
    const board_count = if (field(payload, "board")) |text| try parseCardList(text, &board) else 0;
    if (board_count > 5) return error.InvalidCardCount;
    const range_text = field(payload, "range") orelse "random";
    const villain = if (std.mem.eql(u8, range_text, "random")) cardlab.poker.range.Range.random() else try cardlab.poker.range.Range.parse(range_text);
    const ranges = [_]*const cardlab.poker.range.Range{&villain};
    const trials = try unsignedField(payload, "trials", 50_000);
    if (trials == 0 or trials > max_equity_trials) return error.IterationLimit;
    const seed = try unsignedField(payload, "seed", engine_seed);
    const result = try cardlab.poker.equity.calculate(.{
        .hero = hero[0..2].*,
        .board = board[0..board_count],
        .opponent_ranges = &ranges,
        .simulations = trials,
        .seed = seed,
        .exact_threshold = try unsignedField(payload, "exact_threshold", 2_000_000),
    });
    try write("{{\"protocol\":\"{s}\",\"ok\":true,\"calculation_type\":\"{s}\",\"wins\":{d:.6},\"losses\":{d:.6},\"ties\":{d:.6},\"equity\":{d:.9},\"samples\":{d},\"seed\":{d}}}", .{ protocol_version, @tagName(result.calculation_type), result.wins, result.losses, result.ties, result.equity, result.samples, seed });
}

fn pokerNew(payload: []const u8) !void {
    const count: u8 = @intCast(try unsignedField(payload, "players", 2));
    if (count < 2 or count > cardlab.poker.state.MAX_PLAYERS) return error.InvalidPlayerCount;
    var stacks = [_]u64{0} ** cardlab.poker.state.MAX_PLAYERS;
    if (field(payload, "stacks")) |text| {
        var values = std.mem.splitScalar(u8, text, ',');
        var index: usize = 0;
        while (values.next()) |value| {
            if (index >= count) return error.InvalidStacks;
            stacks[index] = try std.fmt.parseInt(u64, value, 10);
            index += 1;
        }
        if (index != count) return error.InvalidStacks;
    } else {
        for (0..count) |index| stacks[index] = 1000;
    }
    const config = cardlab.poker.state.Config{
        .game_id = try unsignedField(payload, "game", 1),
        .hand_id = try unsignedField(payload, "hand", 1),
        .player_count = count,
        .button = @intCast(try unsignedField(payload, "button", 0)),
        .small_blind = try unsignedField(payload, "sb", 5),
        .big_blind = try unsignedField(payload, "bb", 10),
        .ante = try unsignedField(payload, "ante", 0),
        .stacks = stacks,
    };
    poker_game = try cardlab.poker.state.State.init(config, try unsignedField(payload, "seed", engine_seed));
    try pokerState("viewer=0;visibility=player");
}

fn pokerState(payload: []const u8) !void {
    const truth = &(poker_game orelse return error.PokerNotStarted);
    const viewer: u8 = @intCast(try unsignedField(payload, "viewer", truth.currentActor() orelse 0));
    const policy = try visibilityPolicy(field(payload, "visibility") orelse "player");
    const view = try cardlab.poker.observation.observe(truth, viewer, policy, @intCast(try unsignedField(payload, "visible_mask", 0)));
    var out = writer();
    try out.print("{{\"protocol\":\"{s}\",\"ok\":true,\"game_id\":{d},\"hand_id\":{d},\"street\":\"{s}\",\"viewer\":{d},\"visibility\":\"{s}\",\"actor\":", .{ protocol_version, view.game_id, view.hand_id, @tagName(view.street), viewer, @tagName(policy) });
    try jsonOptionalU8(&out, view.actor);
    try out.print(",\"button\":{d},\"pot\":{d},\"board\":[", .{ view.button, view.pot });
    for (view.board, 0..) |card, index| {
        if (index > 0) try out.writeByte(',');
        if (card) |value| try jsonCard(&out, value) else try out.writeAll("null");
    }
    try out.writeAll("],\"players\":[");
    for (view.players[0..view.player_count], 0..) |player, seat| {
        if (seat > 0) try out.writeByte(',');
        try out.print("{{\"seat\":{d},\"stack\":{d},\"committed\":{d},\"status\":\"{s}\",\"hole\":[", .{ seat, player.stack, player.committed_total, @tagName(player.status) });
        for (player.hole, 0..) |card, index| {
            if (index > 0) try out.writeByte(',');
            if (card) |value| try jsonCard(&out, value) else try out.writeAll("null");
        }
        try out.writeAll("]}");
    }
    try out.writeAll("],\"legal\":");
    try jsonPokerLegal(&out, view.legal);
    try out.writeByte('}');
    commit(&out);
}

fn pokerLegal() !void {
    const truth = &(poker_game orelse return error.PokerNotStarted);
    var out = writer();
    try out.print("{{\"protocol\":\"{s}\",\"ok\":true,\"actor\":", .{protocol_version});
    try jsonOptionalU8(&out, truth.currentActor());
    try out.writeAll(",\"legal\":");
    try jsonPokerLegal(&out, truth.legalActions());
    try out.writeByte('}');
    commit(&out);
}

fn pokerAction(payload: []const u8) !void {
    var truth = &(poker_game orelse return error.PokerNotStarted);
    const seat: u8 = @intCast(try unsignedField(payload, "seat", truth.currentActor() orelse return error.NoCurrentActor));
    const text = field(payload, "action") orelse return error.MissingAction;
    const action: cardlab.poker.state.Action = if (std.mem.eql(u8, text, "fold")) .fold else if (std.mem.eql(u8, text, "check")) .check else if (std.mem.eql(u8, text, "call")) .call else if (std.mem.eql(u8, text, "allin")) .all_in else if (std.mem.startsWith(u8, text, "bet:")) .{ .bet = try std.fmt.parseInt(u64, text[4..], 10) } else if (std.mem.startsWith(u8, text, "raise:")) .{ .raise_to = try std.fmt.parseInt(u64, text[6..], 10) } else return error.InvalidAction;
    try truth.applyAction(seat, action);
    try pokerState(payload);
}

fn pokerPolicy(payload: []const u8) !void {
    var truth = &(poker_game orelse return error.PokerNotStarted);
    const actor = truth.currentActor() orelse return error.NoCurrentActor;
    const observation = try cardlab.poker.observation.observe(truth, actor, .player_view, 0);
    const name = field(payload, "policy") orelse "passive";
    const policy: cardlab.poker.policy.Policy = if (std.mem.eql(u8, name, "random"))
        .{ .random = .{} }
    else if (std.mem.eql(u8, name, "passive"))
        .{ .passive = .{} }
    else if (std.mem.eql(u8, name, "aggressive"))
        .{ .aggressive = .{} }
    else
        return error.InvalidPolicy;
    const distribution = policy.actionDistribution(&observation, observation.legal, &policy_rng);
    const action = try distribution.sample(&policy_rng);
    try truth.applyAction(actor, action);
    try pokerState(payload);
}
fn pokerHistory() !void {
    const truth = &(poker_game orelse return error.PokerNotStarted);
    var out = writer();
    try out.print("{{\"protocol\":\"{s}\",\"ok\":true,\"event_hash\":\"{x}\",\"events\":[", .{ protocol_version, cardlab.determinism.hashEvents(&truth.history) });
    for (truth.history.slice(), 0..) |event, index| {
        if (index > 0) try out.writeByte(',');
        try out.print("{{\"sequence\":{d},\"kind\":\"{s}\",\"actor\":", .{ event.sequence, @tagName(std.meta.activeTag(event.payload)) });
        try jsonOptionalU8(&out, event.actor);
        try out.writeByte('}');
    }
    try out.writeAll("]}");
    commit(&out);
}

fn pokerReplay(payload: []const u8) !void {
    const truth = &(poker_game orelse return error.PokerNotStarted);
    if (truth.history.len == 0) return error.EmptyHistory;
    var replay = cardlab.poker.replay.Replay.init(truth.config, truth.history);
    const event_index: u16 = @intCast(try unsignedField(payload, "event", truth.history.len - 1));
    try replay.jumpToEvent(event_index);
    var out = writer();
    try out.print("{{\"protocol\":\"{s}\",\"ok\":true,\"event\":{d},\"cursor\":{d},\"street\":\"{s}\",\"pot\":{d},\"finished\":{},\"board\":[", .{ protocol_version, event_index, replay.cursor, @tagName(replay.current.street), replay.current.pot, replay.current.finished });
    for (replay.current.board, 0..) |card, index| {
        if (index > 0) try out.writeByte(',');
        if (card) |value| try jsonCard(&out, value) else try out.writeAll("null");
    }
    try out.writeAll("],\"stacks\":[");
    for (replay.current.players[0..truth.config.player_count], 0..) |player, index| {
        if (index > 0) try out.writeByte(',');
        try out.print("{d}", .{player.stack});
    }
    try out.writeAll("]}");
    commit(&out);
}

fn blackjackNew(payload: []const u8) !void {
    const decks: u8 = @intCast(try unsignedField(payload, "decks", 1));
    var rules = cardlab.blackjack.BlackjackRules{ .decks = decks };
    if (field(payload, "soft17")) |value| rules.dealer_soft_17 = if (std.mem.eql(u8, value, "hit")) .hit else .stand;
    var rng = cardlab.Rng.init(try unsignedField(payload, "seed", engine_seed));
    const shoe = try cardlab.blackjack.Shoe.init(rules, &rng);
    blackjack_game = try cardlab.blackjack.Round.init(rules, shoe, try signedField(payload, "balance", 1000), try signedField(payload, "wager", 10));
    try blackjackState();
}

fn blackjackState() !void {
    const round = &(blackjack_game orelse return error.BlackjackNotStarted);
    var out = writer();
    try out.print("{{\"protocol\":\"{s}\",\"ok\":true,\"phase\":\"{s}\",\"balance\":{d},\"current_hand\":{d},\"dealer_up\":", .{ protocol_version, @tagName(round.phase), round.balance, round.current_hand });
    if (round.dealer.count > 0) try jsonCard(&out, round.dealer.cards[0]) else try out.writeAll("null");
    try out.writeAll(",\"hands\":[");
    for (round.player_hands[0..round.hand_count], 0..) |hand, index| {
        if (index > 0) try out.writeByte(',');
        const value = hand.value();
        try out.writeAll("{\"cards\":[");
        for (hand.cards[0..hand.count], 0..) |card, card_index| {
            if (card_index > 0) try out.writeByte(',');
            try jsonCard(&out, card);
        }
        try out.print("],\"total\":{d},\"soft\":{},\"bust\":{},\"wager\":{d},\"status\":\"{s}\"}}", .{ value.total, value.soft, value.bust, hand.wager, @tagName(hand.status) });
    }
    try out.writeAll("],\"legal\":");
    try jsonBlackjackLegal(&out, round.legalActions());
    try out.writeByte('}');
    commit(&out);
}

fn blackjackLegal() !void {
    const round = &(blackjack_game orelse return error.BlackjackNotStarted);
    var out = writer();
    try out.print("{{\"protocol\":\"{s}\",\"ok\":true,\"legal\":", .{protocol_version});
    try jsonBlackjackLegal(&out, round.legalActions());
    try out.writeByte('}');
    commit(&out);
}

fn blackjackAction(payload: []const u8) !void {
    var round = &(blackjack_game orelse return error.BlackjackNotStarted);
    const text = field(payload, "action") orelse return error.MissingAction;
    const action: cardlab.blackjack.Action = if (std.mem.eql(u8, text, "hit")) .hit else if (std.mem.eql(u8, text, "stand")) .stand else if (std.mem.eql(u8, text, "double")) .double else if (std.mem.eql(u8, text, "split")) .split else if (std.mem.eql(u8, text, "surrender")) .surrender else return error.InvalidAction;
    try round.apply(action);
    try blackjackState();
}

fn blackjackSolve(payload: []const u8) !void {
    var player: [7]cardlab.Card = undefined;
    if (try parseCardList(field(payload, "player") orelse return error.MissingPlayerCards, &player) != 2) return error.InvalidCardCount;
    const dealer = try cardlab.Card.parse(field(payload, "dealer") orelse return error.MissingDealer);
    const decks: u8 = @intCast(try unsignedField(payload, "decks", 1));
    var shoe = cardlab.blackjack.solver.ShoeCounts.full(decks);
    for (player[0..2]) |card| try shoe.remove(cardlab.blackjack.solver.countRank(card.rank()));
    try shoe.remove(cardlab.blackjack.solver.countRank(dealer.rank()));
    var solver = cardlab.blackjack.Solver.init(std.heap.page_allocator, .{ .decks = decks });
    defer solver.deinit();
    const values = try solver.evaluate(.{
        .player = cardlab.blackjack.solver.SolverHand.two(cardlab.blackjack.solver.countRank(player[0].rank()), cardlab.blackjack.solver.countRank(player[1].rank())),
        .dealer_up = cardlab.blackjack.solver.countRank(dealer.rank()),
        .remaining = shoe,
    });
    var out = writer();
    try out.print("{{\"protocol\":\"{s}\",\"ok\":true,\"values\":{{", .{protocol_version});
    try optionalFloatField(&out, "stand", values.stand, true);
    try optionalFloatField(&out, "hit", values.hit, false);
    try optionalFloatField(&out, "double", values.double, false);
    try optionalFloatField(&out, "split", values.split, false);
    try optionalFloatField(&out, "surrender", values.surrender, false);
    try out.writeAll("},\"best\":");
    if (values.best()) |best| try out.print("{{\"action\":\"{s}\",\"ev\":{d:.9},\"gap\":{d:.9}}}", .{ @tagName(best.action), best.ev, best.gap }) else try out.writeAll("null");
    try out.writeByte('}');
    commit(&out);
}

fn cfrKuhn(payload: []const u8) !void {
    const iterations = try unsignedField(payload, "iterations", 10_000);
    if (iterations > max_cfr_iterations) return error.IterationLimit;
    var trainer = cardlab.cfr.kuhn.Trainer{};
    const stats = trainer.train(iterations);
    try write("{{\"protocol\":\"{s}\",\"ok\":true,\"game\":\"Kuhn poker\",\"holdem_solver\":false,\"iterations\":{d},\"mean_player_zero_utility\":{d:.9}}}", .{ protocol_version, stats.total_iterations, stats.mean_player_zero_utility });
}
fn cfrLeduc(payload: []const u8) !void {
    const iterations = try unsignedField(payload, "iterations", 100);
    if (iterations > max_leduc_iterations) return error.IterationLimit;
    var trainer = cardlab.cfr.leduc.Trainer{};
    const stats = trainer.train(iterations);
    try write("{{\"protocol\":\"{s}\",\"ok\":true,\"game\":\"fixed-limit Leduc poker\",\"holdem_solver\":false,\"iterations\":{d},\"deals_traversed\":{d},\"information_sets\":{d},\"mean_player_zero_utility\":{d:.9}}}", .{ protocol_version, stats.total_iterations, stats.deals_traversed, stats.information_sets, stats.mean_player_zero_utility });
}
fn trainingMetadata(payload: []const u8) !void {
    const mode_text = field(payload, "mode") orelse "BEGINNER";
    const mode = std.meta.stringToEnum(cardlab.training.Mode, mode_text) orelse return error.InvalidTrainingMode;
    const visibility = field(payload, "visibility") orelse "player";
    _ = try visibilityPolicy(visibility);
    const rules = cardlab.training.assistance(mode);
    try write("{{\"protocol\":\"{s}\",\"ok\":true,\"mode\":\"{s}\",\"visibility\":\"{s}\",\"explanation_before_action\":{},\"metrics_before_action\":{},\"recommendation_before_action\":{},\"review_after_action\":{}}}", .{ protocol_version, mode_text, visibility, rules.explanation_before_action, rules.metrics_before_action, rules.recommendation_before_action, rules.review_after_action });
}
fn bestHands() !void {
    var out = writer();
    try out.print("{{\"protocol\":\"{s}\",\"ok\":true,\"hands\":[", .{protocol_version});
    for (cardlab.poker.best_hands.hierarchy, 0..) |entry, index| {
        if (index > 0) try out.writeByte(',');
        try out.writeAll("{\"category\":");
        try jsonString(&out, entry.name);
        try out.writeAll(",\"example\":");
        try jsonString(&out, entry.example);
        try out.writeAll(",\"description\":");
        try jsonString(&out, entry.description);
        try out.writeAll(",\"tie_breaker\":");
        try jsonString(&out, entry.tie_breaker);
        try out.writeByte('}');
    }
    try out.writeAll("]}");
    commit(&out);
}

fn writer() std.Io.Writer {
    return std.Io.Writer.fixed(&response_buffer);
}
fn commit(out: *std.Io.Writer) void {
    response_length = out.end;
}
fn write(comptime format: []const u8, args: anytype) !void {
    var out = writer();
    try out.print(format, args);
    commit(&out);
}
fn writeError(code: []const u8, message: []const u8, status: u32) u32 {
    var out = writer();
    out.print("{{\"protocol\":\"{s}\",\"ok\":false,\"error\":{{\"code\":", .{protocol_version}) catch return status;
    jsonString(&out, code) catch return status;
    out.writeAll(",\"message\":") catch return status;
    jsonString(&out, message) catch return status;
    out.writeAll("}}") catch return status;
    commit(&out);
    return status;
}
fn errorCode(err: anyerror) []const u8 {
    return switch (err) {
        error.InvalidProtocol => "invalid_protocol",
        error.UnknownOperation => "unknown_operation",
        error.PokerNotStarted => "poker_not_started",
        error.BlackjackNotStarted => "blackjack_not_started",
        error.IterationLimit => "limit_exceeded",
        error.IllegalAction, error.NotPlayersTurn => "illegal_action",
        else => "invalid_request",
    };
}
fn field(payload: []const u8, name: []const u8) ?[]const u8 {
    var fields = std.mem.splitScalar(u8, payload, ';');
    while (fields.next()) |item| {
        const equals = std.mem.indexOfScalar(u8, item, '=') orelse continue;
        if (std.mem.eql(u8, item[0..equals], name)) return item[equals + 1 ..];
    }
    return null;
}
fn unsignedField(payload: []const u8, name: []const u8, default: u64) !u64 {
    return if (field(payload, name)) |value| std.fmt.parseInt(u64, value, 10) else default;
}
fn signedField(payload: []const u8, name: []const u8, default: i64) !i64 {
    return if (field(payload, name)) |value| std.fmt.parseInt(i64, value, 10) else default;
}
fn parseCardList(text: []const u8, destination: *[7]cardlab.Card) !usize {
    var tokens = std.mem.splitScalar(u8, text, ',');
    var count: usize = 0;
    while (tokens.next()) |token| {
        if (count == destination.len) return error.InvalidCardCount;
        destination[count] = try cardlab.Card.parse(token);
        count += 1;
    }
    return count;
}
fn visibilityPolicy(text: []const u8) !cardlab.poker.observation.VisibilityPolicy {
    if (std.mem.eql(u8, text, "player")) return .player_view;
    if (std.mem.eql(u8, text, "scenario")) return .scenario_view;
    if (std.mem.eql(u8, text, "training")) return .training_reveal;
    if (std.mem.eql(u8, text, "debug")) return .omniscient_debug;
    return error.InvalidVisibility;
}
fn jsonString(out: *std.Io.Writer, text: []const u8) !void {
    try out.writeByte(34);
    try out.writeAll(text);
    try out.writeByte(34);
}
fn jsonCard(out: *std.Io.Writer, card: cardlab.Card) !void {
    const text = card.format();
    try out.writeByte(34);
    try out.writeAll(&text);
    try out.writeByte(34);
}
fn jsonOptionalU8(out: *std.Io.Writer, value: ?u8) !void {
    if (value) |number| try out.print("{d}", .{number}) else try out.writeAll("null");
}
fn jsonPokerLegal(out: *std.Io.Writer, legal: cardlab.poker.state.LegalActions) !void {
    try out.print("{{\"fold\":{},\"check\":{},\"call\":{},\"bet\":{},\"raise\":{},\"all_in\":{},\"amount_to_call\":{d},\"min_bet\":{d},\"min_raise_to\":{d},\"max_to\":{d}}}", .{ legal.fold, legal.check, legal.call, legal.bet, legal.raise, legal.all_in, legal.amount_to_call, legal.min_bet, legal.min_raise_to, legal.max_to });
}
fn jsonBlackjackLegal(out: *std.Io.Writer, legal: cardlab.blackjack.engine.LegalActions) !void {
    try out.print("{{\"hit\":{},\"stand\":{},\"double\":{},\"split\":{},\"surrender\":{}}}", .{ legal.hit, legal.stand, legal.double, legal.split, legal.surrender });
}
fn optionalFloatField(out: *std.Io.Writer, name: []const u8, value: ?f64, first: bool) !void {
    if (!first) try out.writeByte(',');
    try jsonString(out, name);
    try out.writeByte(':');
    if (value) |number| try out.print("{d:.9}", .{number}) else try out.writeAll("null");
}
