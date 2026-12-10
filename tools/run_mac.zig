//! Opens a built Biblio.app, for `zig build run-mac` and `zig build run-mac-vm`.
//!
//!   run_mac host STAGE APP [MOCK_DIR]
//!   run_mac vm STAGE APP TERRARIUM LAYER [MOCK_DIR]
//!
//! Both copy APP to STAGE/Biblio.app, leaving Xcode's build alone. With MOCK_DIR (a theme of
//! core/mock, beside its `shared`), the copy carries the fixtures, since the sandboxed app reads
//! nothing outside itself, and opens with BIBLIO_MOCK pointing at them.
//!
//! host: re-signs the copy as Xcode signed it, so the Keychain still knows the app, and opens it
//! on this Mac.
//! vm: signs the copy ad hoc, boots LAYER in a terrarium window (ephemeral, 4 GB), installs the
//! app in the guest's /Applications, opens it, and returns when the window closes.

const std = @import("std");

const usage =
    \\usage: run_mac host STAGE APP [MOCK_DIR]
    \\       run_mac vm STAGE APP TERRARIUM LAYER [MOCK_DIR]
    \\
;

const Where = enum { host, vm };

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(a);
    const where = if (args.len > 1) std.meta.stringToEnum(Where, args[1]) else null;
    const counts: [2]usize = switch (where orelse return usageError()) {
        .host => .{ 4, 5 },
        .vm => .{ 6, 7 },
    };
    if (args.len != counts[0] and args.len != counts[1]) return usageError();
    const stage = args[2];
    const built = args[3];
    const mock: ?[]const u8 = if (args.len == counts[1]) args[args.len - 1] else null;

    const app = try std.fs.path.join(a, &.{ stage, "Biblio.app" });
    try run(io, &.{ "rm", "-rf", app });
    try run(io, &.{ "mkdir", "-p", stage });
    try run(io, &.{ "ditto", built, app });
    if (mock) |dir| {
        const resources = try std.fs.path.join(a, &.{ app, "Contents", "Resources", "mock" });
        try run(io, &.{ "mkdir", "-p", resources });
        try run(io, &.{ "cp", "-R", dir, try std.fs.path.join(a, &.{ dir, "..", "shared" }), resources });
    }

    switch (where.?) {
        .host => {
            if (mock != null) try run(io, &.{ "codesign", "--force", "--deep", "--sign", try identity(a, io, built), "--preserve-metadata=entitlements", app });
            const env = if (mock) |dir| try mockEnv(a, "/", app, dir) else null;
            try run(io, if (env) |e| &.{ "open", "--env", e, app } else &.{ "open", app });
        },
        .vm => try runInGuest(a, io, stage, app, args[4], args[5], mock),
    }
}

fn runInGuest(a: std.mem.Allocator, io: std.Io, stage: []const u8, app: []const u8, terrarium: []const u8, layer: []const u8, mock: ?[]const u8) !void {
    // Ad hoc: a guest has no signing identity to trust, and a fresh guest has no Keychain items.
    try run(io, &.{ "codesign", "--force", "--deep", "--sign", "-", "--preserve-metadata=entitlements", app });
    const archive = try std.fs.path.join(a, &.{ stage, "Biblio.app.tgz" });
    try run(io, &.{ "tar", "czf", archive, "-C", stage, "Biblio.app" });

    var window = try std.process.spawn(io, .{
        .argv = &.{ terrarium, "run", layer, "--ephemeral", "--memory", "4096", "--by", "biblio-run-mac-vm" },
        .stdout = .pipe,
    });
    defer window.kill(io);
    // `run` prints the VM's ID once it boots, then stays until its window closes.
    var buf: [256]u8 = undefined;
    var out = window.stdout.?.readerStreaming(io, &buf);
    const line = out.interface.takeDelimiter('\n') catch null orelse return fail("terrarium run printed no VM ID", .{});
    const vm = try a.dupe(u8, std.mem.trim(u8, line, " \r\t"));

    try run(io, &.{ terrarium, "wait", vm });
    try run(io, &.{ terrarium, "put", vm, archive, "/tmp/Biblio.app.tgz" });
    const open = if (mock) |dir|
        try std.fmt.allocPrint(a, "open --env '{s}' /Applications/Biblio.app", .{try mockEnv(a, "/Applications", "Biblio.app", dir)})
    else
        "open /Applications/Biblio.app";
    const install = try std.fmt.allocPrint(a, "rm -rf /Applications/Biblio.app && tar xzf /tmp/Biblio.app.tgz -C /Applications && {s}", .{open});
    try run(io, &.{ terrarium, "exec", vm, "/bin/sh", "-c", install });
    std.debug.print("Biblio is open in guest {s}; close its window to stop the guest.\n", .{vm});
    _ = try window.wait(io);
}

/// BIBLIO_MOCK=…/Biblio.app/Contents/Resources/mock/THEME, for the app at `parent`/`app`.
fn mockEnv(a: std.mem.Allocator, parent: []const u8, app: []const u8, dir: []const u8) ![]const u8 {
    const theme = std.fs.path.basename(std.mem.trimEnd(u8, dir, "/"));
    const path = if (std.fs.path.isAbsolute(app)) app else try std.fs.path.join(a, &.{ parent, app });
    return std.fmt.allocPrint(a, "BIBLIO_MOCK={s}/Contents/Resources/mock/{s}", .{ path, theme });
}

/// The identity Xcode signed `app` with ("Apple Development: …"), or "-" if ad hoc.
fn identity(a: std.mem.Allocator, io: std.Io, app: []const u8) ![]const u8 {
    const result = try std.process.run(a, io, .{ .argv = &.{ "codesign", "-dvv", app } });
    var lines = std.mem.splitScalar(u8, result.stderr, '\n');
    while (lines.next()) |l| {
        if (std.mem.startsWith(u8, l, "Authority=")) return l["Authority=".len..];
    }
    return "-";
}

fn run(io: std.Io, argv: []const []const u8) !void {
    var child = try std.process.spawn(io, .{ .argv = argv });
    const term = try child.wait(io);
    if (!term.success()) return fail("{s} {f}", .{ argv[0], term });
}

fn fail(comptime format: []const u8, args: anytype) error{Failed} {
    std.debug.print("run_mac: " ++ format ++ "\n", args);
    return error.Failed;
}

fn usageError() noreturn {
    std.debug.print("{s}", .{usage});
    std.process.exit(2);
}
