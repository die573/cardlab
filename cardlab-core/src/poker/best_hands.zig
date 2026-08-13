const evaluator = @import("evaluator.zig");

pub const CategoryInfo = struct {
    category: evaluator.Category,
    name: []const u8,
    example: []const u8,
    description: []const u8,
    tie_breaker: []const u8,
};

pub const hierarchy = [_]CategoryInfo{
    .{ .category = .straight_flush, .name = "Straight Flush", .example = "As Ks Qs Js Ts", .description = "Five consecutive ranks of one suit.", .tie_breaker = "Highest card; an ace-low straight is five-high." },
    .{ .category = .four_of_a_kind, .name = "Four of a Kind", .example = "As Ad Ah Ac Kd", .description = "Four cards of one rank.", .tie_breaker = "Quad rank, then the kicker." },
    .{ .category = .full_house, .name = "Full House", .example = "As Ad Ah Kc Kd", .description = "Three of one rank and two of another.", .tie_breaker = "Trip rank, then pair rank." },
    .{ .category = .flush, .name = "Flush", .example = "As Js 9s 5s 3s", .description = "Five cards of one suit that are not consecutive.", .tie_breaker = "Compare ranks from highest to lowest." },
    .{ .category = .straight, .name = "Straight", .example = "9s 8d 7h 6c 5d", .description = "Five consecutive ranks in mixed suits.", .tie_breaker = "Highest card; an ace-low straight is five-high." },
    .{ .category = .three_of_a_kind, .name = "Three of a Kind", .example = "As Ad Ah 5c 3d", .description = "Three cards of one rank.", .tie_breaker = "Trip rank, then kickers from high to low." },
    .{ .category = .two_pair, .name = "Two Pair", .example = "As Ad 9h 9c 3d", .description = "Two distinct pairs.", .tie_breaker = "Higher pair, lower pair, then kicker." },
    .{ .category = .one_pair, .name = "One Pair", .example = "As Ad 9h 5c 3d", .description = "Two cards of one rank.", .tie_breaker = "Pair rank, then kickers from high to low." },
    .{ .category = .high_card, .name = "High Card", .example = "As Kd 9h 5c 3d", .description = "No higher category is made.", .tie_breaker = "Compare ranks from highest to lowest." },
};

pub fn info(category: evaluator.Category) *const CategoryInfo {
    for (&hierarchy) |*entry| {
        if (entry.category == category) return entry;
    }
    unreachable;
}
