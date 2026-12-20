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

const Test = struct {
    pub const Result = enum { AC, WA, TLE, ERR };

    input_file: Io.File,
    output_file: Io.File,

    // avoid false sharing (hopefully)
    result: Result align(atomic.cache_line) = undefined,

    const SelectResult = union(enum) {
        done: anyerror!bool,
        timeout: anyerror!void,
    };

    fn run(self: *@This()) Io.Cancelable!void {
        defer {
            self.input_file.close(io);
            self.output_file.close(io);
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
                self.result = if (res catch {
                    self.result = .ERR;
                    return;
                }) .AC else .WA;
            },
            .timeout => {
                self.result = .TLE;
            },
        }
    }
};

var gpa: mem.Allocator = undefined;
var io: Io = undefined;
var timeout: Io.Duration = undefined;
var argv: ArrayList([:0]const u8) = .empty;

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
    const dir = try Io.Dir.cwd().openDir(io, args.next() orelse return error.MissingTestDirectory, .{ .iterate = true });
    defer dir.close(io);

    // timeout in seconds
    timeout = .fromSeconds(try fmt.parseUnsigned(u8, args.next() orelse return error.MissingTestTimeout, 10));

    // run command
    defer argv.deinit(gpa);
    try argv.append(gpa, args.next() orelse return error.MissingTestCommand);
    while (args.next()) |arg| try argv.append(gpa, arg);

    // find every input file
    var tests: ArrayList(Test) = .empty;
    defer tests.deinit(gpa);

    var dir_iter = dir.iterate();
    while (try dir_iter.next(io)) |entry| {
        if (!mem.endsWith(u8, entry.name, ".in")) continue;

        const output_file_name = try gpa.print("{s}out", .{entry.name[0 .. entry.name.len - 2]});
        defer gpa.free(output_file_name);

        try tests.append(gpa, .{ .input_file = try dir.openFile(io, entry.name, .{}), .output_file = try dir.openFile(io, output_file_name, .{}) });
    }

    // run
    var group: Io.Group = .init;
    defer group.cancel(io);

    for (tests.items) |*self|
        group.async(io, Test.run, .{self});

    try group.await(io);

    // print stats
    var stats: EnumArray(Test.Result, usize) = .initFill(0);
    for (tests.items, 1..) |case, i| {
        debug.print("{d} {s}\n", .{ i, @tagName(case.result) });
        stats.getPtr(case.result).* += 1;
    }

    try stdout.print("{d}/{d} {d}/{d}/{d}", .{ stats.get(.AC), tests.items.len, stats.get(.WA), stats.get(.TLE), stats.get(.ERR) });
    try stdout.flush();
}
