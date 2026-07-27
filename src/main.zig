const std = @import("std");
const model = @import("model.zig");

const max_request_bytes = 16 * 1024;

fn parseU32(value: []const u8, fallback: u32) u32 {
    return std.fmt.parseInt(u32, value, 10) catch fallback;
}

fn applyQuery(config: *model.Config, query: []const u8) void {
    var pairs = std.mem.splitScalar(u8, query, '&');
    while (pairs.next()) |pair| {
        const equals = std.mem.indexOfScalar(u8, pair, '=') orelse continue;
        const key = pair[0..equals];
        const value = pair[equals + 1 ..];
        const parsed = parseU32(value, 0);
        if (std.mem.eql(u8, key, "worker_processes")) {
            config.workerProcesses = parsed;
        } else if (std.mem.eql(u8, key, "requests_per_second")) {
            config.requestsPerSecond = parsed;
        } else if (std.mem.eql(u8, key, "allocations_per_request")) {
            config.allocationsPerRequest = parsed;
        } else if (std.mem.eql(u8, key, "small_allocation_bytes")) {
            config.smallAllocationBytes = parsed;
        } else if (std.mem.eql(u8, key, "large_allocation_kib")) {
            config.largeAllocationKiB = parsed;
        } else if (std.mem.eql(u8, key, "large_allocation_percent")) {
            config.largeAllocationPercent = parsed;
        } else if (std.mem.eql(u8, key, "short_lived_percent")) {
            config.shortLivedPercent = parsed;
        } else if (std.mem.eql(u8, key, "long_lived_seconds")) {
            config.longLivedSeconds = parsed;
        } else if (std.mem.eql(u8, key, "worker_rss_limit_mib")) {
            config.workerRssLimitMiB = parsed;
        } else if (std.mem.eql(u8, key, "cold_start_ms")) {
            config.coldStartMs = parsed;
        } else if (std.mem.eql(u8, key, "run_seconds")) {
            config.runSeconds = parsed;
        } else if (std.mem.eql(u8, key, "seed") and parsed > 0) {
            config.seed = parsed;
        }
    }
}

fn sendResponse(
    allocator: std.mem.Allocator,
    stream: std.net.Stream,
    status: u16,
    status_text: []const u8,
    content_type: []const u8,
    body: []const u8,
    cache_control: []const u8,
    extra_headers: []const u8,
) !void {
    const headers = try std.fmt.allocPrint(
        allocator,
        "HTTP/1.1 {d} {s}\r\n" ++
            "Content-Type: {s}\r\n" ++
            "Content-Length: {d}\r\n" ++
            "Connection: close\r\n" ++
            "X-Content-Type-Options: nosniff\r\n" ++
            "Cache-Control: {s}\r\n" ++
            "{s}\r\n",
        .{ status, status_text, content_type, body.len, cache_control, extra_headers },
    );
    try stream.writeAll(headers);
    try stream.writeAll(body);
}

fn sendJsonError(
    allocator: std.mem.Allocator,
    stream: std.net.Stream,
    status: u16,
    status_text: []const u8,
    body: []const u8,
) !void {
    try sendResponse(
        allocator,
        stream,
        status,
        status_text,
        "application/json; charset=utf-8",
        body,
        "no-store",
        "",
    );
}

fn serveAsset(
    allocator: std.mem.Allocator,
    stream: std.net.Stream,
    path: []const u8,
) !void {
    var filename: []const u8 = undefined;
    var content_type: []const u8 = undefined;
    var cache_control: []const u8 = "public, max-age=300";
    if (std.mem.eql(u8, path, "/") or std.mem.eql(u8, path, "/index.html")) {
        filename = "index.html";
        content_type = "text/html; charset=utf-8";
        cache_control = "no-cache";
    } else if (std.mem.eql(u8, path, "/styles.css")) {
        filename = "styles.css";
        content_type = "text/css; charset=utf-8";
    } else if (std.mem.eql(u8, path, "/app.js")) {
        filename = "app.js";
        content_type = "text/javascript; charset=utf-8";
    } else {
        return sendJsonError(allocator, stream, 404, "Not Found", "{\"error\":\"not found\"}");
    }

    const public_dir = std.process.getEnvVarOwned(allocator, "PUBLIC_DIR") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => try allocator.dupe(u8, "public"),
        else => return err,
    };
    const full_path = try std.fs.path.join(allocator, &.{ public_dir, filename });
    const body = std.fs.cwd().readFileAlloc(allocator, full_path, 2 * 1024 * 1024) catch {
        return sendJsonError(
            allocator,
            stream,
            500,
            "Internal Server Error",
            "{\"error\":\"asset unavailable\"}",
        );
    };
    try sendResponse(allocator, stream, 200, "OK", content_type, body, cache_control, "");
}

fn handleConnection(backing_allocator: std.mem.Allocator, stream: std.net.Stream) !void {
    var arena = std.heap.ArenaAllocator.init(backing_allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    var buffer: [max_request_bytes]u8 = undefined;
    var total: usize = 0;
    while (total < buffer.len) {
        const received = try stream.read(buffer[total..]);
        if (received == 0) break;
        total += received;
        if (std.mem.indexOf(u8, buffer[0..total], "\r\n\r\n") != null) break;
    }
    if (total == buffer.len) {
        return sendJsonError(
            allocator,
            stream,
            431,
            "Request Header Fields Too Large",
            "{\"error\":\"request too large\"}",
        );
    }

    const request = buffer[0..total];
    const line_end = std.mem.indexOf(u8, request, "\r\n") orelse {
        return sendJsonError(allocator, stream, 400, "Bad Request", "{\"error\":\"bad request\"}");
    };
    var parts = std.mem.splitScalar(u8, request[0..line_end], ' ');
    const method = parts.next() orelse "";
    const target = parts.next() orelse "";
    const version = parts.next() orelse "";
    if (method.len == 0 or target.len == 0 or !std.mem.startsWith(u8, version, "HTTP/")) {
        return sendJsonError(allocator, stream, 400, "Bad Request", "{\"error\":\"bad request\"}");
    }
    if (!std.mem.eql(u8, method, "GET")) {
        return sendResponse(
            allocator,
            stream,
            405,
            "Method Not Allowed",
            "application/json; charset=utf-8",
            "{\"error\":\"method not allowed\"}",
            "no-store",
            "Allow: GET\r\n",
        );
    }

    const query_start = std.mem.indexOfScalar(u8, target, '?');
    const path = if (query_start) |index| target[0..index] else target;
    const query = if (query_start) |index| target[index + 1 ..] else "";
    if (std.mem.eql(u8, path, "/healthz")) {
        return sendResponse(
            allocator,
            stream,
            200,
            "OK",
            "text/plain; charset=utf-8",
            "ok",
            "no-store",
            "",
        );
    }
    if (std.mem.eql(u8, path, "/api/simulate")) {
        var config = model.defaultConfig();
        applyQuery(&config, query);
        const response = try model.simulate(allocator, config);
        const body = try std.json.stringifyAlloc(allocator, response, .{});
        return sendResponse(
            allocator,
            stream,
            200,
            "OK",
            "application/json; charset=utf-8",
            body,
            "no-store",
            "",
        );
    }
    return serveAsset(allocator, stream, path);
}

fn environment(
    allocator: std.mem.Allocator,
    key: []const u8,
    fallback: []const u8,
) ![]u8 {
    return std.process.getEnvVarOwned(allocator, key) catch |err| switch (err) {
        error.EnvironmentVariableNotFound => allocator.dupe(u8, fallback),
        else => err,
    };
}

fn runServer(allocator: std.mem.Allocator) !void {
    const host = try environment(allocator, "HOST", "127.0.0.1");
    defer allocator.free(host);
    if (!std.mem.eql(u8, host, "127.0.0.1") and
        !std.mem.eql(u8, host, "localhost") and
        !std.mem.eql(u8, host, "0.0.0.0"))
    {
        std.debug.print("HOST must be 127.0.0.1, localhost, or 0.0.0.0\n", .{});
        return error.InvalidHost;
    }
    const address_host = if (std.mem.eql(u8, host, "localhost")) "127.0.0.1" else host;

    const port_text = try environment(allocator, "PORT", "8080");
    defer allocator.free(port_text);
    const port = std.fmt.parseInt(u16, port_text, 10) catch {
        std.debug.print("PORT must be between 0 and 65535\n", .{});
        return error.InvalidPort;
    };

    const address = try std.net.Address.parseIp(address_host, port);
    var server = try address.listen(.{ .reuse_address = true });
    defer server.deinit();
    const actual_port = server.listen_address.getPort();
    try std.io.getStdOut().writer().print(
        "{{\"event\":\"server.started\",\"url\":\"http://{s}:{d}\",\"runtime\":\"zig-0.14\"}}\n",
        .{ address_host, actual_port },
    );

    while (true) {
        const connection = try server.accept();
        handleConnection(allocator, connection.stream) catch |err| {
            if (err != error.BrokenPipe and err != error.ConnectionResetByPeer) {
                std.log.err("connection failed: {s}", .{@errorName(err)});
            }
        };
        connection.stream.close();
    }
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();
    const arguments = try std.process.argsAlloc(allocator);
    defer std.process.argsFree(allocator, arguments);

    if (arguments.len == 2 and std.mem.eql(u8, arguments[1], "--json")) {
        var arena = std.heap.ArenaAllocator.init(allocator);
        defer arena.deinit();
        const response = try model.simulate(arena.allocator(), model.defaultConfig());
        try std.json.stringify(response, .{}, std.io.getStdOut().writer());
        try std.io.getStdOut().writer().writeByte('\n');
        return;
    }
    if (arguments.len != 1) {
        std.debug.print("usage: allocator-fragmentation-lab [--json]\n", .{});
        return error.InvalidArguments;
    }
    try runServer(allocator);
}
