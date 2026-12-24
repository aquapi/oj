const std = @import("std");
const Io = std.Io;
const ArrayList = std.ArrayList;
const mem = std.mem;
const heap = std.heap;
const process = std.process;
const debug = std.debug;
const atomic = std.atomic;

const lib_options = @import("lib_options");

const Self = @This();

pub const Judge = struct {
    ptr: *anyopaque,
    vtable: *const VTable,
    pub const VTable = struct { run: *const fn (*anyopaque, gpa: mem.Allocator, io: Io, input: Io.File, expected_output: Io.File, argv: []const []const u8) anyerror!bool };

    pub fn runDefault(_: *anyopaque, gpa: mem.Allocator, io: Io, input: Io.File, expected_output: Io.File, argv: []const []const u8) (Io.Cancelable || process.SpawnError || process.Child.WaitError || Io.Reader.StreamRemainingError)!bool {
        var proc = try process.spawn(io, .{
            .argv = argv,
            .stdin = .{ .file = input },
            .stdout = .pipe,
            .stderr = .ignore,
        });
        defer proc.kill(io);

        // read process output
        var r1_buf: [1024]u8 = undefined;
        var r1_reader = proc.stdout.?.reader(io, &r1_buf);
        const r1 = &r1_reader.interface;

        var w1: Io.Writer.Allocating = .init(gpa);
        defer w1.deinit();

        // read file output
        var r2_buf: [1024]u8 = undefined;
        var r2_reader = expected_output.reader(io, &r2_buf);
        const r2 = &r2_reader.interface;

        var w2: Io.Writer.Allocating = .init(gpa);
        defer w2.deinit();

        while (true) {
            w1.clearRetainingCapacity();

            _ = try r1.streamDelimiterEnding(&w1.writer, '\n');
            const r1_ended = r1.seek == r1.end;
            if (!r1_ended)
                r1.toss(1);

            w2.clearRetainingCapacity();

            _ = try r2.streamDelimiterEnding(&w2.writer, '\n');
            const r2_ended = r2.seek == r2.end;
            if (!r2_ended)
                r2.toss(1);

            // r1_ended and r2_ended should have the same state to continue
            if (r1_ended ^ r2_ended or !mem.eql(
                u8,
                mem.trim(u8, w1.written(), &std.ascii.whitespace),
                mem.trim(u8, w2.written(), &std.ascii.whitespace),
            ))
                return false;

            // both stream ended
            if (r1_ended)
                return switch (try proc.wait(io)) {
                    .exited => |code| code == 0,
                    else => false,
                };
        }
    }
    pub fn initDefault() Judge {
        return .{ .ptr = undefined, .vtable = &.{ .run = runDefault } };
    }

    pub fn run(self: Judge, gpa: mem.Allocator, io: Io, input: Io.File, expected_output: Io.File, argv: []const []const u8) anyerror!bool {
        return self.vtable.run(self.ptr, gpa, io, input, expected_output, argv);
    }
};

pub const Result = enum { AC, WA, TLE, ERR };

dir: Io.Dir,

dir_iter: Io.Dir.Iterator,
dir_iter_mutex: Io.Mutex = .init,

timeout: Io.Duration,
argv: []const []const u8,

results_mutex: Io.Mutex = .init,
results: ArrayList(struct { name: []const u8, value: Result }) = .empty,

pub fn deinit(self: *Self, gpa: mem.Allocator) void {
    for (self.results.items) |result|
        gpa.free(result.name);
    self.results.deinit(gpa);
}

pub const SpawnError = Io.Cancelable || Io.File.OpenError || Io.ConcurrentError || Io.Dir.Iterator.Error || mem.Allocator.Error;
pub fn spawn(self: *Self, gpa: mem.Allocator, io: Io, evaluator: Judge) SpawnError!void {
    const dir = self.dir;

    const timeout = self.timeout;
    const argv = self.argv;

    while (true) {
        var name: []const u8 = undefined;
        {
            // lock until next entry is found
            try self.dir_iter_mutex.lock(io);
            defer self.dir_iter_mutex.unlock(io);

            while (try self.dir_iter.next(io)) |entry| {
                if (!mem.endsWith(u8, entry.name, ".in")) continue;
                name = try gpa.dupe(u8, entry.name[0 .. entry.name.len - ".in".len]);
                break;
            } else return;
        }
        errdefer gpa.free(name);

        var arena: heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const arena_gpa = arena.allocator();

        const input_file = try dir.openFile(io, try arena_gpa.print("{s}.in", .{name}), .{});
        defer input_file.close(io);

        const output_file = try dir.openFile(io, try arena_gpa.print("{s}.out", .{name}), .{});
        defer output_file.close(io);

        // run
        var result: Result = .ERR;

        const SelectResult = union(enum) {
            done: anyerror!bool,
            timeout: anyerror!void,
        };
        var select_buf: [2]SelectResult = undefined;
        var select: Io.Select(SelectResult) = .init(io, &select_buf);
        defer select.cancelDiscard();

        try select.concurrent(.done, Judge.run, .{ evaluator, arena_gpa, io, input_file, output_file, argv });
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

        // add to results
        try self.results_mutex.lock(io);
        defer self.results_mutex.unlock(io);

        if (lib_options.debug_log)
            debug.print("{s} {s}\n", .{ @tagName(result), name });

        try self.results.append(gpa, .{ .name = name, .value = result });
    }
}
