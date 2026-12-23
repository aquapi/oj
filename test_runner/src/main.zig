const std = @import("std");
const mem = std.mem;
const heap = std.heap;
const fmt = std.fmt;
const atomic = std.atomic;
const debug = std.debug;
const Io = std.Io;
const EnumArray = std.EnumArray;
const ArrayList = std.ArrayList;

const TestRunner = @import("test_runner");

pub fn main(init: std.process.Init.Minimal) !void {
    // init resources
    const gpa = heap.smp_allocator;

    // var io_runtime: Io.Evented = undefined;
    // try io_runtime.init(gpa, .{ .backing_allocator_needs_mutex = false });
    // defer io_runtime.deinit();

    var io_runtime: Io.Threaded = .init(gpa, .{});
    defer io_runtime.deinit();

    const io = io_runtime.io();

    var args = try init.args.iterateAllocator(gpa);
    _ = args.skip();

    // test directory
    const dir = try Io.Dir.cwd().openDir(io, args.next() orelse return error.MissingTestDirectory, .{ .iterate = true });
    defer dir.close(io);

    // timeout in seconds
    const timeout: Io.Duration = .fromSeconds(try fmt.parseUnsigned(u8, args.next() orelse return error.MissingTestTimeout, 10));

    // concurrency
    const remaining_concurrency = try fmt.parseUnsigned(usize, args.next() orelse return error.MissingTestConcurrency, 10);

    // run command
    var argv: ArrayList([:0]const u8) = .empty;
    try argv.append(gpa, args.next() orelse return error.MissingTestCommand);
    while (args.next()) |arg| try argv.append(gpa, arg);

    // run
    var runner: TestRunner = .{ .argv = argv.items, .dir = dir, .dir_iter = dir.iterateAssumeFirstIteration(), .timeout = timeout };
    {
        var group: Io.Group = .init;
        defer group.cancel(io);

        for (0..remaining_concurrency) |_| {
            const Runner = struct {
                pub fn spawn(test_runner: *TestRunner, gpa_: mem.Allocator, io_: Io) void {
                    test_runner.spawn(gpa_, io_) catch {};
                }
            };

            group.async(io, Runner.spawn, .{ &runner, gpa, io });
        }

        try group.await(io);
    }

    // output stuff
    var stats: EnumArray(TestRunner.Result, usize) = .initFill(0);
    for (runner.results.items) |res|
        stats.getPtr(res.value).* += 1;

    var stdout_buf: [1024]u8 = undefined;
    var stdout_writer = Io.File.stdout().writer(io, &stdout_buf);
    const stdout = &stdout_writer.interface;

    try stdout.print("{d}/{d} {d}/{d}/{d}", .{ stats.get(.AC), runner.results.items.len, stats.get(.WA), stats.get(.TLE), stats.get(.ERR) });
    try stdout.flush();
}
