const std = @import("std");

pub const max_seconds = 180;
pub const strategy_count = 4;
pub const event_count = 7;

pub const Config = struct {
    workerProcesses: u32,
    requestsPerSecond: u32,
    allocationsPerRequest: u32,
    smallAllocationBytes: u32,
    largeAllocationKiB: u32,
    largeAllocationPercent: u32,
    shortLivedPercent: u32,
    longLivedSeconds: u32,
    workerRssLimitMiB: u32,
    coldStartMs: u32,
    runSeconds: u32,
    seed: u32,
};

pub const Metrics = struct {
    requests: u64,
    allocatedMiB: f64,
    peakLiveMiB: f64,
    finalLiveMiB: f64,
    peakRssMiB: f64,
    finalRssMiB: f64,
    peakRetainedMiB: f64,
    peakReclaimableMiB: f64,
    peakFragmentationPercent: f64,
    peakRssToLiveRatio: f64,
    pageReusePercent: f64,
    returnedMiB: f64,
    allocationP99Us: f64,
    maintenanceP99Ms: f64,
    rssBudgetBreaches: u32,
    workerRecycles: u32,
    coldStarts: u32,
    impactedRequests: u64,
};

pub const TimelinePoint = struct {
    second: u32,
    liveMiB: f64,
    rssMiB: f64,
    retainedMiB: f64,
    reclaimableMiB: f64,
    allocationP99Us: f64,
    returnedMiB: f64,
    coldStarts: u32,
};

pub const Event = struct {
    timestampMs: u32,
    workerId: u32,
    allocatorArena: []const u8,
    sizeClass: []const u8,
    action: []const u8,
    allocatedKiB: f64,
    freedKiB: f64,
    liveMiB: f64,
    residentMiB: f64,
    retainedMiB: f64,
    reclaimableMiB: f64,
    allocationLatencyUs: f64,
    recycleReason: []const u8,
};

pub const StrategyResult = struct {
    policy: []const u8,
    name: []const u8,
    kicker: []const u8,
    description: []const u8,
    tradeoff: []const u8,
    color: []const u8,
    recommended: bool,
    metrics: Metrics,
    timeline: []TimelinePoint,
    events: []Event,
};

pub const Response = struct {
    config: Config,
    strategies: []StrategyResult,
};

const Policy = enum {
    mixed,
    segregated,
    arenas,
    recycling,
};

const Definition = struct {
    kind: Policy,
    policy: []const u8,
    name: []const u8,
    kicker: []const u8,
    description: []const u8,
    tradeoff: []const u8,
    color: []const u8,
    recommended: bool,
    reuse_efficiency: f64,
    purge_fraction: f64,
    reclaimable_fraction: f64,
    metadata_mib: f64,
    base_p99_us: f64,
    search_cost_per_mib: f64,
};

const definitions = [_]Definition{
    .{
        .kind = .mixed,
        .policy = "mixed_lifetime_heap",
        .name = "Mixed-lifetime heap",
        .kicker = "small + large · short + long",
        .description = "Unrelated allocation sizes and lifetimes share one general-purpose heap and its page runs.",
        .tradeoff = "Simple ownership hides stranded free space: live bytes fall while partially occupied pages remain resident.",
        .color = "#ff5b4d",
        .recommended = false,
        .reuse_efficiency = 0.58,
        .purge_fraction = 0.01,
        .reclaimable_fraction = 0.16,
        .metadata_mib = 4.0,
        .base_p99_us = 2.2,
        .search_cost_per_mib = 0.018,
    },
    .{
        .kind = .segregated,
        .policy = "segregated_size_classes",
        .name = "Segregated pools",
        .kicker = "size classes · lifetime hints",
        .description = "Small, large, short-lived, and retained objects use separate modeled page pools.",
        .tradeoff = "Reuse and page release improve, at the cost of pool metadata, tuning, and stranded capacity between classes.",
        .color = "#6f89ff",
        .recommended = false,
        .reuse_efficiency = 0.92,
        .purge_fraction = 0.12,
        .reclaimable_fraction = 0.68,
        .metadata_mib = 10.0,
        .base_p99_us = 1.5,
        .search_cost_per_mib = 0.004,
    },
    .{
        .kind = .arenas,
        .policy = "request_arenas",
        .name = "Request arenas",
        .kicker = "group lifetime · reset once",
        .description = "Request-scoped objects share arenas that reset together; escaping objects are copied to a retained pool.",
        .tradeoff = "Near-zero fragmentation needs explicit lifetime boundaries and careful handling of values that outlive a request.",
        .color = "#4bd3a3",
        .recommended = true,
        .reuse_efficiency = 0.98,
        .purge_fraction = 0.62,
        .reclaimable_fraction = 0.94,
        .metadata_mib = 14.0,
        .base_p99_us = 0.8,
        .search_cost_per_mib = 0.001,
    },
    .{
        .kind = .recycling,
        .policy = "rss_worker_recycling",
        .name = "RSS-bounded recycling",
        .kicker = "hard bound · cold replacement",
        .description = "Workers keep the mixed heap but restart one at a time after crossing the configured RSS budget.",
        .tradeoff = "Residency becomes bounded and observable, but cold starts treat the symptom and discard warm process state.",
        .color = "#ffb44d",
        .recommended = false,
        .reuse_efficiency = 0.58,
        .purge_fraction = 0.01,
        .reclaimable_fraction = 0.16,
        .metadata_mib = 4.0,
        .base_p99_us = 2.2,
        .search_cost_per_mib = 0.018,
    },
};

pub fn defaultConfig() Config {
    return .{
        .workerProcesses = 8,
        .requestsPerSecond = 160,
        .allocationsPerRequest = 60,
        .smallAllocationBytes = 512,
        .largeAllocationKiB = 32,
        .largeAllocationPercent = 4,
        .shortLivedPercent = 88,
        .longLivedSeconds = 12,
        .workerRssLimitMiB = 32,
        .coldStartMs = 450,
        .runSeconds = 60,
        .seed = 6137,
    };
}

fn clamp(value: u32, minimum: u32, maximum: u32) u32 {
    return @min(maximum, @max(minimum, value));
}

pub fn normalizeConfig(input: Config) Config {
    const defaults = defaultConfig();
    var config = input;
    if (config.workerProcesses == 0) config.workerProcesses = defaults.workerProcesses;
    if (config.requestsPerSecond == 0) config.requestsPerSecond = defaults.requestsPerSecond;
    if (config.allocationsPerRequest == 0) config.allocationsPerRequest = defaults.allocationsPerRequest;
    if (config.smallAllocationBytes == 0) config.smallAllocationBytes = defaults.smallAllocationBytes;
    if (config.largeAllocationKiB == 0) config.largeAllocationKiB = defaults.largeAllocationKiB;
    if (config.largeAllocationPercent == 0) config.largeAllocationPercent = defaults.largeAllocationPercent;
    if (config.shortLivedPercent == 0) config.shortLivedPercent = defaults.shortLivedPercent;
    if (config.longLivedSeconds == 0) config.longLivedSeconds = defaults.longLivedSeconds;
    if (config.workerRssLimitMiB == 0) config.workerRssLimitMiB = defaults.workerRssLimitMiB;
    if (config.coldStartMs == 0) config.coldStartMs = defaults.coldStartMs;
    if (config.runSeconds == 0) config.runSeconds = defaults.runSeconds;
    if (config.seed == 0) config.seed = defaults.seed;

    config.workerProcesses = clamp(config.workerProcesses, 1, 64);
    config.requestsPerSecond = clamp(config.requestsPerSecond, 10, 5000);
    config.allocationsPerRequest = clamp(config.allocationsPerRequest, 4, 1000);
    config.smallAllocationBytes = clamp(config.smallAllocationBytes, 16, 16384);
    config.largeAllocationKiB = clamp(config.largeAllocationKiB, 4, 4096);
    config.largeAllocationPercent = clamp(config.largeAllocationPercent, 1, 60);
    config.shortLivedPercent = clamp(config.shortLivedPercent, 40, 99);
    config.longLivedSeconds = clamp(config.longLivedSeconds, 2, 60);
    config.workerRssLimitMiB = clamp(config.workerRssLimitMiB, 16, 4096);
    config.coldStartMs = clamp(config.coldStartMs, 50, 5000);
    config.runSeconds = clamp(config.runSeconds, 10, max_seconds);
    return config;
}

fn nextRandom(state: *u32) u32 {
    state.* = state.* *% 1664525 +% 1013904223;
    return state.*;
}

fn jitter(state: *u32) f64 {
    const bucket: i32 = @as(i32, @intCast(nextRandom(state) % 101)) - 50;
    return 1.0 + @as(f64, @floatFromInt(bucket)) / 1000.0;
}

fn roundOne(value: f64) f64 {
    return @round(value * 10.0) / 10.0;
}

fn baseAllocationMiB(config: Config) f64 {
    const small_ratio = @as(f64, @floatFromInt(100 - config.largeAllocationPercent)) / 100.0;
    const large_ratio = @as(f64, @floatFromInt(config.largeAllocationPercent)) / 100.0;
    const mean_bytes = small_ratio * @as(f64, @floatFromInt(config.smallAllocationBytes)) +
        large_ratio * @as(f64, @floatFromInt(config.largeAllocationKiB * 1024));
    return @as(f64, @floatFromInt(config.requestsPerSecond)) *
        @as(f64, @floatFromInt(config.allocationsPerRequest)) *
        mean_bytes / (1024.0 * 1024.0);
}

fn eventSizeClass(index: usize) []const u8 {
    return switch (index % 4) {
        0 => "512B",
        1 => "4KiB",
        2 => "32KiB",
        else => "retained",
    };
}

fn arenaName(kind: Policy, worker_id: u32) []const u8 {
    _ = worker_id;
    return switch (kind) {
        .mixed, .recycling => "worker.heap",
        .segregated => "sizeclass.short",
        .arenas => "request.arena",
    };
}

fn simulateStrategy(
    allocator: std.mem.Allocator,
    config: Config,
    workload: []const f64,
    definition: Definition,
) !StrategyResult {
    const timeline = try allocator.alloc(TimelinePoint, config.runSeconds);
    const events = try allocator.alloc(Event, event_count);

    const short_ratio = @as(f64, @floatFromInt(config.shortLivedPercent)) / 100.0;
    const long_ratio = 1.0 - short_ratio;
    const base_rss = 32.0 + @as(f64, @floatFromInt(config.workerProcesses)) * 2.0;
    const rss_budget = @as(f64, @floatFromInt(config.workerRssLimitMiB * config.workerProcesses));

    var holes_mib: f64 = 0.0;
    var long_live_mib: f64 = 0.0;
    var total_allocated: f64 = 0.0;
    var total_reused: f64 = 0.0;
    var total_returned: f64 = 0.0;
    var peak_live: f64 = 0.0;
    var peak_rss: f64 = 0.0;
    var peak_retained: f64 = 0.0;
    var peak_reclaimable: f64 = 0.0;
    var peak_fragmentation: f64 = 0.0;
    var peak_allocation_p99: f64 = 0.0;
    var maintenance_p99: f64 = 0.0;
    var budget_breaches: u32 = 0;
    var worker_recycles: u32 = 0;
    var cold_starts: u32 = 0;
    var impacted_requests: u64 = 0;

    for (timeline, 0..) |*point, second| {
        const allocated_mib = workload[second];
        const long_new = allocated_mib * long_ratio;
        const expired = if (second >= config.longLivedSeconds)
            workload[second - config.longLivedSeconds] * long_ratio
        else
            0.0;
        long_live_mib = @max(0.0, long_live_mib + long_new - expired);
        const short_active = allocated_mib * short_ratio * 0.18;
        const live_mib = long_live_mib + short_active;
        const freed_mib = allocated_mib * short_ratio + expired;

        const reused_mib = @min(holes_mib, allocated_mib * definition.reuse_efficiency);
        holes_mib = @max(0.0, holes_mib - reused_mib) + freed_mib;
        var returned_mib = holes_mib * definition.purge_fraction;
        holes_mib -= returned_mib;

        var second_cold_starts: u32 = 0;
        var rss_mib = base_rss + definition.metadata_mib + live_mib + holes_mib;
        if (rss_mib > rss_budget) {
            budget_breaches += 1;
            if (definition.kind == .recycling) {
                const recycled_holes = holes_mib /
                    @as(f64, @floatFromInt(config.workerProcesses)) * 0.92;
                holes_mib = @max(0.0, holes_mib - recycled_holes);
                returned_mib += recycled_holes;
                worker_recycles += 1;
                cold_starts += 1;
                second_cold_starts = 1;
                const requests_per_worker = @as(f64, @floatFromInt(config.requestsPerSecond)) /
                    @as(f64, @floatFromInt(config.workerProcesses));
                impacted_requests += @as(u64, @intFromFloat(@ceil(
                    requests_per_worker * @as(f64, @floatFromInt(config.coldStartMs)) / 1000.0,
                )));
                rss_mib = base_rss + definition.metadata_mib + live_mib + holes_mib;
                maintenance_p99 = @max(maintenance_p99, @as(f64, @floatFromInt(config.coldStartMs)));
            }
        }

        const reclaimable_mib = holes_mib * definition.reclaimable_fraction;
        const retained_mib = holes_mib - reclaimable_mib;
        const fragmentation = if (live_mib + holes_mib > 0.0)
            holes_mib / (live_mib + holes_mib) * 100.0
        else
            0.0;
        const allocation_p99 = definition.base_p99_us +
            holes_mib * definition.search_cost_per_mib;

        if (definition.kind == .arenas) {
            maintenance_p99 = @max(maintenance_p99, 0.4 + returned_mib * 0.006);
        } else if (definition.kind == .segregated) {
            maintenance_p99 = @max(maintenance_p99, 0.2 + returned_mib * 0.01);
        }

        total_allocated += allocated_mib;
        total_reused += reused_mib;
        total_returned += returned_mib;
        peak_live = @max(peak_live, live_mib);
        peak_rss = @max(peak_rss, rss_mib);
        peak_retained = @max(peak_retained, retained_mib);
        peak_reclaimable = @max(peak_reclaimable, reclaimable_mib);
        peak_fragmentation = @max(peak_fragmentation, fragmentation);
        peak_allocation_p99 = @max(peak_allocation_p99, allocation_p99);

        point.* = .{
            .second = @intCast(second + 1),
            .liveMiB = roundOne(live_mib),
            .rssMiB = roundOne(rss_mib),
            .retainedMiB = roundOne(retained_mib),
            .reclaimableMiB = roundOne(reclaimable_mib),
            .allocationP99Us = roundOne(allocation_p99),
            .returnedMiB = roundOne(returned_mib),
            .coldStarts = second_cold_starts,
        };
    }

    const final_point = timeline[timeline.len - 1];
    for (events, 0..) |*event, index| {
        const timeline_index = @min(
            timeline.len - 1,
            (index * @max(@as(usize, 1), timeline.len - 1)) / (event_count - 1),
        );
        const point = timeline[timeline_index];
        const worker_id: u32 = @intCast((index * 3 + 1) % config.workerProcesses);
        const action = if (point.coldStarts > 0)
            "worker_recycle"
        else switch (definition.kind) {
            .mixed => if (index % 2 == 0) "free_batch" else "allocate_batch",
            .segregated => if (index % 2 == 0) "return_pages" else "reuse_sizeclass",
            .arenas => if (index % 2 == 0) "arena_reset" else "copy_escape",
            .recycling => if (index % 2 == 0) "free_batch" else "allocate_batch",
        };
        event.* = .{
            .timestampMs = @intCast(point.second * 1000 + @as(u32, @intCast(index * 37))),
            .workerId = worker_id,
            .allocatorArena = arenaName(definition.kind, worker_id),
            .sizeClass = eventSizeClass(index),
            .action = action,
            .allocatedKiB = roundOne(workload[timeline_index] * 1024.0),
            .freedKiB = roundOne(workload[timeline_index] * short_ratio * 1024.0),
            .liveMiB = point.liveMiB,
            .residentMiB = point.rssMiB,
            .retainedMiB = point.retainedMiB,
            .reclaimableMiB = point.reclaimableMiB,
            .allocationLatencyUs = point.allocationP99Us,
            .recycleReason = if (point.coldStarts > 0) "rss_budget" else "",
        };
    }

    return .{
        .policy = definition.policy,
        .name = definition.name,
        .kicker = definition.kicker,
        .description = definition.description,
        .tradeoff = definition.tradeoff,
        .color = definition.color,
        .recommended = definition.recommended,
        .metrics = .{
            .requests = @as(u64, config.requestsPerSecond) * config.runSeconds,
            .allocatedMiB = roundOne(total_allocated),
            .peakLiveMiB = roundOne(peak_live),
            .finalLiveMiB = final_point.liveMiB,
            .peakRssMiB = roundOne(peak_rss),
            .finalRssMiB = final_point.rssMiB,
            .peakRetainedMiB = roundOne(peak_retained),
            .peakReclaimableMiB = roundOne(peak_reclaimable),
            .peakFragmentationPercent = roundOne(peak_fragmentation),
            .peakRssToLiveRatio = roundOne(peak_rss / @max(1.0, peak_live)),
            .pageReusePercent = roundOne(total_reused / @max(1.0, total_allocated) * 100.0),
            .returnedMiB = roundOne(total_returned),
            .allocationP99Us = roundOne(peak_allocation_p99),
            .maintenanceP99Ms = roundOne(maintenance_p99),
            .rssBudgetBreaches = budget_breaches,
            .workerRecycles = worker_recycles,
            .coldStarts = cold_starts,
            .impactedRequests = impacted_requests,
        },
        .timeline = timeline,
        .events = events,
    };
}

pub fn simulate(allocator: std.mem.Allocator, input: Config) !Response {
    const config = normalizeConfig(input);
    const strategies = try allocator.alloc(StrategyResult, strategy_count);
    var workload: [max_seconds]f64 = [_]f64{0.0} ** max_seconds;
    var random_state = config.seed;
    const base_mib = baseAllocationMiB(config);
    for (workload[0..config.runSeconds]) |*value| {
        value.* = base_mib * jitter(&random_state);
    }
    for (strategies, definitions) |*strategy, definition| {
        strategy.* = try simulateStrategy(
            allocator,
            config,
            workload[0..config.runSeconds],
            definition,
        );
    }
    return .{ .config = config, .strategies = strategies };
}

fn findStrategy(response: Response, policy: []const u8) StrategyResult {
    for (response.strategies) |strategy| {
        if (std.mem.eql(u8, strategy.policy, policy)) return strategy;
    }
    unreachable;
}

test "default workload exposes RSS retention" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const response = try simulate(arena.allocator(), defaultConfig());
    try std.testing.expectEqual(@as(usize, strategy_count), response.strategies.len);
    const mixed = findStrategy(response, "mixed_lifetime_heap");
    const segregated = findStrategy(response, "segregated_size_classes");
    const arenas = findStrategy(response, "request_arenas");
    const recycling = findStrategy(response, "rss_worker_recycling");
    try std.testing.expect(mixed.metrics.peakRssMiB > arenas.metrics.peakRssMiB * 2.5);
    try std.testing.expect(mixed.metrics.peakFragmentationPercent > 80.0);
    try std.testing.expect(segregated.metrics.pageReusePercent > mixed.metrics.pageReusePercent);
    try std.testing.expect(arenas.metrics.returnedMiB > mixed.metrics.returnedMiB);
    try std.testing.expect(recycling.metrics.workerRecycles > 0);
    try std.testing.expectEqual(@as(usize, defaultConfig().runSeconds), mixed.timeline.len);
    try std.testing.expectEqual(@as(usize, event_count), mixed.events.len);
}

test "normalization clamps untrusted input" {
    var config = defaultConfig();
    config.workerProcesses = 999;
    config.requestsPerSecond = 999_999;
    config.largeAllocationPercent = 99;
    config.shortLivedPercent = 1;
    config.runSeconds = 999;
    config.seed = 0;
    const normalized = normalizeConfig(config);
    try std.testing.expectEqual(@as(u32, 64), normalized.workerProcesses);
    try std.testing.expectEqual(@as(u32, 5000), normalized.requestsPerSecond);
    try std.testing.expectEqual(@as(u32, 60), normalized.largeAllocationPercent);
    try std.testing.expectEqual(@as(u32, 40), normalized.shortLivedPercent);
    try std.testing.expectEqual(@as(u32, max_seconds), normalized.runSeconds);
    try std.testing.expectEqual(defaultConfig().seed, normalized.seed);
}

test "same seed produces deterministic JSON" {
    var first_arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer first_arena.deinit();
    var second_arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer second_arena.deinit();
    const first = try simulate(first_arena.allocator(), defaultConfig());
    const second = try simulate(second_arena.allocator(), defaultConfig());
    const first_json = try std.json.stringifyAlloc(std.testing.allocator, first, .{});
    defer std.testing.allocator.free(first_json);
    const second_json = try std.json.stringifyAlloc(std.testing.allocator, second, .{});
    defer std.testing.allocator.free(second_json);
    try std.testing.expectEqualStrings(first_json, second_json);
}
