const std = @import("std");

pub const algorithm = "cardlab-rng-v1";

/// CardLab RNG v1 is SplitMix64 with a fixed state transition and output
/// permutation. This implementation is owned by CardLab rather than delegated
/// to a standard-library PRNG whose sequence may change across Zig versions.
pub const Rng = struct {
    original_seed: u64,
    state: u64,

    pub fn init(seed: u64) Rng {
        return .{ .original_seed = seed, .state = seed };
    }

    pub fn reset(self: *Rng) void {
        self.state = self.original_seed;
    }

    pub fn nextU64(self: *Rng) u64 {
        self.state +%= 0x9e3779b97f4a7c15;
        var value = self.state;
        value = (value ^ (value >> 30)) *% 0xbf58476d1ce4e5b9;
        value = (value ^ (value >> 27)) *% 0x94d049bb133111eb;
        return value ^ (value >> 31);
    }

    /// Uniform integer in [0, upper_bound), using rejection to avoid modulo
    /// bias. Consumption is deterministic for a given seed and bound sequence.
    pub fn uniformBelow(self: *Rng, upper_bound: u64) u64 {
        std.debug.assert(upper_bound > 0);
        const threshold = (0 -% upper_bound) % upper_bound;
        while (true) {
            const value = self.nextU64();
            if (value >= threshold) return value % upper_bound;
        }
    }

    pub fn metadata(self: Rng) Metadata {
        return .{ .algorithm = algorithm, .seed = self.original_seed };
    }
};

pub const Metadata = struct {
    algorithm: []const u8,
    seed: u64,
};

test "rng v1 has a stable golden sequence" {
    var rng = Rng.init(0);
    try std.testing.expectEqual(@as(u64, 0xe220a8397b1dcdaf), rng.nextU64());
    try std.testing.expectEqual(@as(u64, 0x6e789e6aa1b965f4), rng.nextU64());
    try std.testing.expectEqual(@as(u64, 0x06c45d188009454f), rng.nextU64());
}

test "rng reset and metadata preserve reproducibility inputs" {
    var rng = Rng.init(9_384_729_847);
    const first = rng.nextU64();
    _ = rng.nextU64();
    rng.reset();
    try std.testing.expectEqual(first, rng.nextU64());
    try std.testing.expectEqualStrings(algorithm, rng.metadata().algorithm);
    try std.testing.expectEqual(@as(u64, 9_384_729_847), rng.metadata().seed);
}
