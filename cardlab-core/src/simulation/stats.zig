const std = @import("std");
const calculation = @import("../calculation.zig");

pub const RunningStats = struct {
    count: u64 = 0,
    mean: f64 = 0.0,
    m2: f64 = 0.0,
    wins: u64 = 0,
    losses: u64 = 0,
    ties: u64 = 0,

    pub fn add(self: *RunningStats, value: f64) void {
        self.count += 1;
        const count_float: f64 = @floatFromInt(self.count);
        const delta = value - self.mean;
        self.mean += delta / count_float;
        self.m2 += delta * (value - self.mean);
    }

    pub fn addOutcome(self: *RunningStats, outcome: Outcome) void {
        switch (outcome) {
            .win => {
                self.wins += 1;
                self.add(1.0);
            },
            .loss => {
                self.losses += 1;
                self.add(0.0);
            },
            .tie => {
                self.ties += 1;
                self.add(0.5);
            },
        }
    }

    pub fn merge(self: *RunningStats, other: RunningStats) void {
        if (other.count == 0) return;
        if (self.count == 0) {
            self.* = other;
            return;
        }
        const total = self.count + other.count;
        const delta = other.mean - self.mean;
        self.mean += delta * @as(f64, @floatFromInt(other.count)) / @as(f64, @floatFromInt(total));
        self.m2 += other.m2 + delta * delta *
            @as(f64, @floatFromInt(self.count)) * @as(f64, @floatFromInt(other.count)) /
            @as(f64, @floatFromInt(total));
        self.count = total;
        self.wins += other.wins;
        self.losses += other.losses;
        self.ties += other.ties;
    }

    pub fn variance(self: RunningStats) f64 {
        return if (self.count > 1)
            self.m2 / @as(f64, @floatFromInt(self.count - 1))
        else
            0.0;
    }

    pub fn standardDeviation(self: RunningStats) f64 {
        return @sqrt(self.variance());
    }

    pub fn standardError(self: RunningStats) f64 {
        if (self.count == 0) return 0.0;
        return self.standardDeviation() / @sqrt(@as(f64, @floatFromInt(self.count)));
    }

    pub fn confidence95(self: RunningStats) calculation.ConfidenceInterval {
        const margin = 1.959963984540054 * self.standardError();
        return .{ .low = self.mean - margin, .high = self.mean + margin, .level = 0.95 };
    }
};

pub const Outcome = enum { win, loss, tie };

test "running statistics merge matches single stream" {
    var all = RunningStats{};
    var left = RunningStats{};
    var right = RunningStats{};
    const values = [_]f64{ 1.0, -2.0, 4.0, 3.0, 8.0, -1.0 };
    for (values, 0..) |value, index| {
        all.add(value);
        if (index < 3) left.add(value) else right.add(value);
    }
    left.merge(right);
    try std.testing.expectEqual(all.count, left.count);
    try std.testing.expectApproxEqAbs(all.mean, left.mean, 0.0000001);
    try std.testing.expectApproxEqAbs(all.variance(), left.variance(), 0.0000001);
}

test "outcome statistics preserve counts and equity mean" {
    var stats = RunningStats{};
    stats.addOutcome(.win);
    stats.addOutcome(.loss);
    stats.addOutcome(.tie);
    try std.testing.expectEqual(@as(u64, 1), stats.wins);
    try std.testing.expectEqual(@as(u64, 1), stats.losses);
    try std.testing.expectEqual(@as(u64, 1), stats.ties);
    try std.testing.expectApproxEqAbs(@as(f64, 0.5), stats.mean, 0.000001);
}
