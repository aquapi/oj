const std = @import("std");
const mem = std.mem;
const heap = std.heap;
const fmt = std.fmt;
const atomic = std.atomic;
const debug = std.debug;
const Io = std.Io;
const EnumArray = std.EnumArray;
const ArrayList = std.ArrayList;

const zio = @import("zio");
const test_runner = @import("test_runner");

var gpa: mem.Allocator = undefined;
var io: Io = undefined;

var dir: Io.Dir = undefined;

var timeout: Io.Duration = undefined;
var semaphore: Io.Semaphore = undefined;

var argv: ArrayList([:0]const u8) = .empty;

var stats: EnumArray(Test.Result, atomic.Value(usize)) = .initFill(.init(0));
var total_tests: atomic.Value(usize) = .init(0);

const Test = struct {
    const Self = @This();

    pub const Result = enum { AC, WA, TLE, ERR };

    output_name: []const u8,
    input_file: Io.File,
    output_file: Io.File,

    result: Result align(atomic.cache_line) = .ERR,

    const InitError = mem.Allocator.Error || Io.File.OpenError;
    fn init(input_name: []const u8) InitError!*Self {
        var self = try gpa.create(Self);
        errdefer gpa.destroy(self);

        self.output_name = try gpa.print("{s}out", .{input_name[0 .. input_name.len - "in".len]});
        errdefer gpa.free(self.output_name);

        self.input_file = try dir.openFile(io, input_name, .{});
        errdefer self.input_file.close(io);

        self.output_file = try dir.openFile(io, self.output_name, .{});
        errdefer self.output_file.close(io);

        _ = total_tests.fetchAdd(1, .acq_rel);

        return self;
    }

    const SelectResult = union(enum) {
        done: anyerror!bool,
        timeout: anyerror!void,
    };
    fn run(self: *Self) Io.Cancelable!void {
        try semaphore.wait(io);
        defer semaphore.post(io);

        defer {
            debug.print("{s} {s}\n", .{ @tagName(self.result), self.output_name[0 .. self.output_name.len - ".out".len] });
            _ = stats.getPtr(self.result).fetchAdd(1, .acq_rel);

            gpa.free(self.output_name);
            self.input_file.close(io);
            self.output_file.close(io);

            gpa.destroy(self);
        }

        var arena: heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();

        var select_buf: [2]SelectResult = undefined;
        var select: Io.Select(SelectResult) = .init(io, &select_buf);
        defer select.cancelDiscard();

        select.concurrent(.done, test_runner.runTest, .{ arena.allocator(), io, self.input_file, self.output_file, argv.items }) catch unreachable;
        select.concurrent(.timeout, Io.sleep, .{ io, timeout, .awake }) catch unreachable;

        switch (try select.await()) {
            .done => |res| {
                self.result = if (res catch return) .AC else .WA;
            },
            .timeout => {
                self.result = .TLE;
            },
        }
    }
};

pub fn main(init: std.process.Init.Minimal) !void {
    // init resources
    gpa = heap.smp_allocator;

    var runtime = try zio.Runtime.init(gpa, .{});
    defer runtime.deinit();
    io = runtime.io();

    var stdout_buf: [1024]u8 = undefined;
    var stdout_writer = Io.File.stdout().writer(io, &stdout_buf);
    const stdout = &stdout_writer.interface;

    var args = try init.args.iterateAllocator(gpa);
    defer args.deinit();
    _ = args.skip();

    // test directory
    dir = try Io.Dir.cwd().openDir(io, args.next() orelse return error.MissingTestDirectory, .{ .iterate = true });
    defer dir.close(io);

    // timeout in seconds
    timeout = .fromSeconds(try fmt.parseUnsigned(u8, args.next() orelse return error.MissingTestTimeout, 10));

    // concurrency
    semaphore = .{ .permits = try fmt.parseUnsigned(usize, args.next() orelse return error.MissingTestConcurrency, 10) };

    // run command
    try argv.append(gpa, args.next() orelse return error.MissingTestCommand);
    while (args.next()) |arg| try argv.append(gpa, arg);

    // run
    var dir_iter = dir.iterate();

    var group: Io.Group = .init;
    defer group.cancel(io);

    while (try dir_iter.next(io)) |entry| {
        if (!mem.endsWith(u8, entry.name, ".in")) continue;
        group.async(io, Test.run, .{try Test.init(entry.name)});
    }

    try group.await(io);

    try stdout.print("{d}/{d} {d}/{d}/{d}", .{ stats.get(.AC).raw, total_tests.raw, stats.get(.WA).raw, stats.get(.TLE).raw, stats.get(.ERR).raw });
    try stdout.flush();
}
