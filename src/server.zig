const std = @import("std");
const log = std.log;
const net = std.net;
const fs = std.fs;
const mem = std.mem;
const json = std.json;

const ServerError = error{
    HeaderMalformed,
    MethodNotSupported,
    ProtoNotSupported,
    UnknownMimeType,
};

const Config = struct {
    title: ?[]const u8 = null,
};

const Request = struct {
    host: []const u8 = undefined,
    request_line: []const u8 = undefined,
    user_agent: []const u8 = undefined,
    mime: []const u8 = undefined,
    path: []const u8 = undefined,
};

const RequestHeaders = enum {
    Host,
    @"User-Agent",
};

// Files available to be served must be embedded here
const static_files = std.StaticStringMap([]const u8).initComptime(.{
    .{ "index.html", @embedFile("static/index.html") },
});

const MIME_TYPES = std.StaticStringMap([]const u8).initComptime(.{
    .{ ".html", "text/html" },
    .{ ".css", "text/css" },
    .{ ".js", "text/javascript" },
    .{ ".svg", "image/svg+xml" },
});

const HTTP_404 = "HTTP/1.1 404 NOT FOUND \r\n" ++
    "Connection: close\r\n" ++
    "Content-Type: text/html; charset=utf8\r\n" ++
    "Content-Length: 9\r\n" ++
    "\r\n" ++
    "NOT FOUND";

fn panic(comptime format: []const u8, args: anytype) noreturn {
    log.err(format, args);
    std.process.exit(1);
}

fn parse_config(path: []const u8) !Config {
    const config_bytes = try fs.cwd().readFileAlloc(std.heap.page_allocator, path, 1024);
    const parsed_config = try json.parseFromSliceLeaky(Config, std.heap.page_allocator, config_bytes, .{ .ignore_unknown_fields = true });

    return parsed_config;
}

fn parse_request(buffer: []u8) !Request {
    var request = Request{};

    // Parse the HTTP header
    var header_iterator = mem.tokenizeSequence(u8, buffer, "\r\n");

    request.request_line = header_iterator.next() orelse return error.HeaderMalformed;

    // Make sure the request path is valid
    var request_line_iterator = mem.tokenizeScalar(u8, request.request_line, ' ');

    const method = request_line_iterator.next().?;
    if (!mem.eql(u8, method, "GET")) return error.MethodNotSupported;

    const path = request_line_iterator.next().?;
    if (path.len <= 0) return error.NoPath;

    const proto = request_line_iterator.next().?;
    if (!mem.eql(u8, proto, "HTTP/1.1")) return error.ProtoNotSupported;

    request.path = if (mem.eql(u8, path, "/")) "/index.html" else path;

    // Store the required headers in out Request struct
    while (header_iterator.next()) |line| {
        const name_slice = mem.sliceTo(line, ':');

        if (name_slice.len == line.len) return error.HeaderMalformed;

        const header_name = std.meta.stringToEnum(RequestHeaders, name_slice) orelse continue;
        const header_value = mem.trimLeft(u8, line[name_slice.len + 1 ..], " ");

        switch (header_name) {
            .Host => request.host = header_value,
            .@"User-Agent" => request.user_agent = header_value,
        }
    }

    // Parse the mime type
    const extension = fs.path.extension(request.path);
    request.mime = MIME_TYPES.get(extension) orelse "application/octet-stream";

    return request;
}

pub fn main() !void {
    log.info("starting server...", .{});

    // TODO: Use the config file parsing for something useful
    // _ = parse_config("config.json") catch |err| {
    //     switch (err) {
    //         error.FileNotFound => panic("missing config file (config.json)", .{}),
    //         else => panic("invalid config ({!})", .{err}),
    //     }
    // };
    const self_addr = try net.Address.parseIp("0.0.0.0", 8008);
    var listener = try self_addr.listen(.{ .reuse_address = true });

    log.info("listening on {}\n", .{self_addr});

    while (listener.accept()) |conn| {
        var recv_buf: [4096]u8 = undefined;
        var recv_total: usize = 0;

        while (conn.stream.read(recv_buf[recv_total..])) |recv_len| {
            if (recv_len == 0) break;

            recv_total += recv_len;

            if (mem.containsAtLeast(u8, recv_buf[0..recv_total], 1, "\r\n\r\n")) break;
        } else |read_err| {
            log.err("could not read request ({})", .{read_err});
            break;
        }

        const recv_data = recv_buf[0..recv_total];

        if (recv_data.len == 0) {
            // Some browsers attempt to optimize for speed
            // by opening a connection to the server once a user highlights
            // a link, but doesn't start sending the request until it's
            // clicked. The request eventually times out so we just
            // discard the request.
            log.warn("got connection but no header!", .{});
            continue;
        }
        const request = try parse_request(recv_data);
        const file = static_files.get(request.path[1..]) orelse {
            _ = try conn.stream.writer().write(HTTP_404);
            continue;
        };

        log.info("serving file '{s}' to {}", .{ request.path, conn.address });

        _ = try conn.stream.writer().print("HTTP/1.1 200 OK \r\n" ++
            "Connection: close\r\n" ++
            "Content-Type: {s}\r\n" ++
            "Content-Length: {}\r\n" ++
            "\r\n", .{ request.mime, file.len });
        _ = try conn.stream.writer().write(file);

        conn.stream.close();
    } else |err| {
        log.err("could not accept request ({})", .{err});
    }
}
