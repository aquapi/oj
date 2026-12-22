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

var stats: struct {
    typ: EnumArray(TestUnit.Result, usize) = .initFill(0),
    total_tests: usize = 0,
    mutex: Io.Mutex = .init,

    fn inc(self: *@This(), typ: TestUnit.Result) Io.Cancelable!void {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);

        self.typ.getPtr(typ).* += 1;
        self.total_tests += 1;
    }
} = .{};

const TestUnit = struct {
    const Self = @This();

    pub const Result = enum { AC, WA, TLE, ERR };
    pub const InitError = mem.Allocator.Error || Io.File.OpenError;
    pub const RunError = Io.Cancelable || Io.ConcurrentError || Io.Dir.Iterator.Error || InitError;

    arena: heap.ArenaAllocator,
    output_name: []const u8,
    input_file: Io.File,
    output_file: Io.File,

    fn init(input_name: []const u8) InitError!*Self {
        const ptr = try gpa.create(Self);
        errdefer gpa.destroy(ptr);

        try ptr.reinit(input_name);
        return ptr;
    }

    // reuse current instance for new tests
    fn reinit(self: *Self, input_name: []const u8) InitError!void {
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

    fn run(self: *Self) RunError!void {
        defer gpa.destroy(self);

        next_test: while (true) {
            {
                defer {
                    self.input_file.close(io);
                    self.output_file.close(io);
                    self.arena.deinit();
                }

                var result: Result = .ERR;

                const SelectResult = union(enum) {
                    done: anyerror!bool,
                    timeout: anyerror!void,
                };
                var select_buf: [2]SelectResult = undefined;
                var select: Io.Select(SelectResult) = .init(io, &select_buf);
                defer select.cancelDiscard();

                try select.concurrent(.done, test_runner.runUnit, .{ self.arena.allocator(), io, self.input_file, self.output_file, argv.items });
                try select.concurrent(.timeout, Io.sleep, .{ io, timeout, .awake });

                switch (try select.await()) {
                    .done => |res| {
                        result = blk: {
                            break :blk if (res catch break :blk .ERR) .AC else .WA;
                        };
                    },
                    .timeout => {
                        result = .TLE;
                    },
                }

                // only increase when run successfully
                try stats.inc(result);
                debug.print("{s} {s}\n", .{ @tagName(result), self.output_name[0 .. self.output_name.len - ".out".len] });
            }

            // lock until next entry is found
            {
                try dir_iter.mutex.lock(io);
                defer dir_iter.mutex.unlock(io);

                while (try dir_iter.iter.next(io)) |entry| {
                    if (!mem.endsWith(u8, entry.name, ".in")) continue;

                    try self.reinit(entry.name);
                    continue :next_test;
                }

                return;
            }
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

                group.async(io, struct {
                    pub fn run(unit: *TestUnit) void {
                        unit.run() catch {};
                    }
                }.run, .{try TestUnit.init(entry.name)});
            } else break;
        }
    }

    try group.await(io);

    try stdout.print("{d}/{d} {d}/{d}/{d}", .{ stats.typ.get(.AC), stats.total_tests, stats.typ.get(.WA), stats.typ.get(.TLE), stats.typ.get(.ERR) });
    try stdout.flush();
}
