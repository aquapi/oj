const std = @import("std");
const Io = std.Io;
const mem = std.mem;
const process = std.process;
const debug = std.debug;
const atomic = std.atomic;

const Self = @This();

fn trim(line: []const u8) []const u8 {
    return mem.trim(u8, line, &std.ascii.whitespace);
}

const ProcessResult = union(enum) {
    exited: std.process.Child.WaitError!std.process.Child.Term,
    timed_out: Io.Cancelable!void,
};

pub const TestError = Io.Cancelable || process.SpawnError || Io.File.OpenError || mem.Allocator.Error || process.Child.WaitError || Io.Reader.StreamRemainingError;
pub fn runTest(gpa: mem.Allocator, io: Io, input: Io.File, expected_output: Io.File, argv: []const []const u8) TestError!bool {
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
        if (r1_ended ^ r2_ended or !mem.eql(u8, trim(w1.written()), trim(w2.written())))
            return false;

        // both stream ended
        if (r1_ended)
            return (try proc.wait(io)).success();
    }
}
