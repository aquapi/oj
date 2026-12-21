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
var dir_iter: struct {
    const Self = @This();

    iter: Io.Dir.Iterator,
    mutex: Io.Mutex = .init,
} = undefined;

var timeout: Io.Duration = undefined;

var argv: ArrayList([:0]const u8) = .empty;

var stats: EnumArray(Test.Result, atomic.Value(usize)) = .initFill(.init(0));
var total_tests: atomic.Value(usize) = .init(0);

const Test = struct {
    const Self = @This();

    pub const Result = enum { AC, WA, TLE, ERR };

    arena: heap.ArenaAllocator,
    output_name: []const u8,
    input_file: Io.File,
    output_file: Io.File,

    const InitError = mem.Allocator.Error || Io.File.OpenError;
    fn init(self: *Self, input_name: []const u8) InitError!void {
        errdefer gpa.destroy(self);

        var arena: heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();

        const arena_gpa = arena.allocator();

        const input_file = try dir.openFile(io, input_name, .{});
        errdefer input_file.close(io);

        const output_name = try arena_gpa.print("{s}out", .{input_name[0 .. input_name.len - "in".len]});

        const output_file = try dir.openFile(io, output_name, .{});
        errdefer output_file.close(io);

        self.* = .{ .arena = arena, .output_name = output_name, .input_file = input_file, .output_file = output_file };
    }

    const SelectResult = union(enum) {
        done: anyerror!bool,
        timeout: anyerror!void,
    };
    fn run(self: *Self) Io.Cancelable!void {
        {
            // only run if this scope is cancelled
            errdefer {
                self.input_file.close(io);
                self.output_file.close(io);

                self.arena.deinit();
            }

            var result: Result = .ERR;

            var select_buf: [2]SelectResult = undefined;
            var select: Io.Select(SelectResult) = .init(io, &select_buf);
            defer select.cancelDiscard();

            select.concurrent(.done, test_runner.runTest, .{ self.arena.allocator(), io, self.input_file, self.output_file, argv.items }) catch unreachable;
            select.concurrent(.timeout, Io.sleep, .{ io, timeout, .awake }) catch unreachable;

            switch (try select.await()) {
                .done => |res| {
                    result = if (res catch return) .AC else .WA;
                },
                .timeout => {
                    result = .TLE;
                },
            }

            debug.print("{s} {s}\n", .{ @tagName(result), self.output_name[0 .. self.output_name.len - ".out".len] });
            _ = stats.getPtr(result).fetchAdd(1, .acq_rel);
            _ = total_tests.fetchAdd(1, .acq_rel);
        }

        // close this test resources and find a new test to run
        self.input_file.close(io);
        self.output_file.close(io);
        self.arena.deinit();

        // lock until next entry is found
        // release the mutex on error.Canceled
        {
            try dir_iter.mutex.lock(io);
            errdefer dir_iter.mutex.unlock(io);

            while (dir_iter.iter.next(io) catch return error.Canceled) |entry| {
                if (!mem.endsWith(u8, entry.name, ".in")) continue;

                self.init(entry.name) catch return error.Canceled;

                // manually unlock if successfully
                dir_iter.mutex.unlock(io);

                // don't double unlock the mutex
                self.run() catch return;
                return;
            }

            // trigger errdefer
            return error.Canceled;
        }
    }
};

pub const zio_options: zio.Options = .{ .scheduling = .pinned };

pub fn main(init: std.process.Init.Minimal) !void {
    // init resources
    gpa = heap.smp_allocator;

    // var io_runtime: Io.Evented = undefined;
    // try io_runtime.init(gpa, .{});
    //  defer io_runtime.deinit();

    var io_runtime = try zio.Runtime.init(gpa, .{});
    defer io_runtime.deinit();
    io = io_runtime.io();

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
    var remaining_concurrency = try fmt.parseUnsigned(usize, args.next() orelse return error.MissingTestConcurrency, 10);

    // run command
    defer argv.deinit(gpa);
    try argv.append(gpa, args.next() orelse return error.MissingTestCommand);
    while (args.next()) |arg| try argv.append(gpa, arg);

    // run
    dir_iter = .{ .iter = dir.iterateAssumeFirstIteration() };

    var group: Io.Group = .init;
    defer group.cancel(io);

    // spawn [concurrency] units
    {
        // lock until all initial entries are found
        // and assigned a concurrency unit
        try dir_iter.mutex.lock(io);
        defer dir_iter.mutex.unlock(io);

        while (remaining_concurrency > 0) : (remaining_concurrency -= 1) {
            if (try dir_iter.iter.next(io)) |entry| {
                if (!mem.endsWith(u8, entry.name, ".in")) continue;

                const ptr = try gpa.create(Test);
                try Test.init(ptr, entry.name);

                group.async(io, Test.run, .{ptr});
            } else break;
        }
    }

    try group.await(io);

    try stdout.print("{d}/{d} {d}/{d}/{d}", .{ stats.get(.AC).raw, total_tests.raw, stats.get(.WA).raw, stats.get(.TLE).raw, stats.get(.ERR).raw });
    try stdout.flush();
}
