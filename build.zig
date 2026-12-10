const std = @import("std");

/// zig build cross          cross-compile the core for Linux, Windows, and Android, plus the GNOME app for Linux,
///                          into zig-out/cross
/// -Dsysroots=DIR           where cross builds keep Debian sysroots, relative to here (default .zig-cache/sysroots)
///
/// zig build run-PLATFORM   build Biblio for PLATFORM and run it here; run-PLATFORM-vm runs it in a guest:
///   run-mac                the Mac app (Debug, signed by apple/Local.xcconfig's team), opened on this Mac
///   run-mac-vm             the Mac app (Debug, ad hoc), in a terrarium macOS guest's window; closing it stops the guest
///   run-terminal           the terminal app, in this terminal
/// -Dmock=books|video       run against the mock library (core/mock), not live libraries
/// -Dterrarium=PATH         the terrarium CLI for run-mac-vm (default terrarium, from PATH)
/// -Dlayer=LAYER            the macOS guest's layer for run-mac-vm (default macos-27.2-quiet)
pub fn build(b: *std.Build) void {
    const sysroots = b.option([]const u8, "sysroots", "Directory for Debian sysroots") orelse ".zig-cache/sysroots";
    const optimize = b.option(std.builtin.OptimizeMode, "optimize", "Optimize mode for cross builds (default small)") orelse .small;
    const opt = b.fmt("-Doptimize={t}", .{optimize});
    // `zig` from PATH, not `b.graph.zig_exe`: the build's configuration is cached with its
    // arguments, and CI restores that cache into a run whose Zig lives somewhere else.
    const zig = "zig";
    addRuns(b, zig);
    const sysroots_path = if (std.fs.path.isAbsolute(sysroots)) b.graph.cwdRelativePath(sysroots) else b.path(sysroots);

    // Cross-compile: Zig links for every target from any host, so no VM is needed. Fetching the
    // GNOME app's Debian sysroots needs a POSIX shell.
    const cross = b.step("cross", "Cross-compile the core and the GNOME app for other platforms");
    const core_targets = [_][]const u8{
        "aarch64-linux-gnu",  "x86_64-linux-gnu",      "aarch64-windows-gnu",
        "x86_64-windows-gnu", "aarch64-linux-android",
    };
    for (core_targets) |t| {
        const run = b.addSystemCommand(&.{ zig, "build", b.fmt("-Dtarget={s}", .{t}), opt, "--build-file" });
        run.addFileArg(b.path("core/build.zig"));
        run.addArg("--prefix");
        run.addDirectoryArg2(b.graph.path(.install_prefix, b.fmt("cross/core-{s}", .{t})), .{});
        cross.dependOn(&run.step);
    }
    const linux_arches = [_]struct { zig: []const u8, deb: []const u8 }{
        .{ .zig = "aarch64", .deb = "arm64" },
        .{ .zig = "x86_64", .deb = "amd64" },
    };
    for (linux_arches) |a| {
        const root = sysroots_path.path(b, a.deb);
        // The script returns at once when an earlier run finished (it leaves a `complete` file).
        const fetch = b.addSystemCommand(&.{"sh"});
        fetch.addFileArg(b.path("gnome/debian-sysroot.sh"));
        fetch.addArg(a.deb);
        fetch.addDirectoryArg2(root, .{});
        fetch.expectExitCode(0);
        fetch.has_side_effects = true;
        const run = b.addSystemCommand(&.{ zig, "build", b.fmt("-Dtarget={s}-linux-gnu", .{a.zig}), opt, "--build-file" });
        run.addFileArg(b.path("gnome/build.zig"));
        run.addDirectoryArg2(root.path(b, "root"), .{ .prefix = "-Dsysroot=" });
        run.addArg("--prefix");
        run.addDirectoryArg2(b.graph.path(.install_prefix, b.fmt("cross/gnome-{s}-linux-gnu", .{a.zig})), .{});
        run.step.dependOn(&fetch.step);
        cross.dependOn(&run.step);
    }
}

const Mock = enum { books, video };

fn addRuns(b: *std.Build, zig: []const u8) void {
    const mock = b.option(Mock, "mock", "Run against the mock library: books or video");
    const terrarium = b.option([]const u8, "terrarium", "The terrarium CLI, for run-mac-vm (default terrarium)") orelse "terrarium";
    const layer = b.option([]const u8, "layer", "The macOS guest's layer, for run-mac-vm (default macos-27.2-quiet)") orelse "macos-27.2-quiet";

    const tool = b.addExecutable(.{ .name = "run_mac", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/run_mac.zig"),
        .target = b.graph.host,
    }) });

    // Each its own derived data: the host build is signed by the team, the guest's isn't.
    const Mac = struct { step: []const u8, about: []const u8, where: []const u8, signed: bool };
    for ([_]Mac{
        .{ .step = "run-mac", .about = "Build the Mac app and open it on this Mac", .where = "host", .signed = true },
        .{ .step = "run-mac-vm", .about = "Build the Mac app and open it in a terrarium macOS guest", .where = "vm", .signed = false },
    }) |m| {
        const derived = b.graph.path(.local_cache, b.fmt("xcode/{s}", .{m.step}));
        const xcode = b.addSystemCommand(&.{ "xcodebuild", "-project" });
        xcode.addDirectoryArg(b.path("apple/Biblio.xcodeproj"));
        xcode.addArgs(&.{ "-scheme", "Biblio", "-configuration", "Debug", "-destination", "platform=macOS,arch=arm64", "-quiet", "-derivedDataPath" });
        xcode.addDirectoryArg2(derived, .{});
        if (!m.signed) xcode.addArg("CODE_SIGNING_ALLOWED=NO");
        xcode.addArg("build");
        xcode.has_side_effects = true;

        const open = b.addRunArtifact(tool);
        open.addArg(m.where);
        open.addDirectoryArg2(b.graph.path(.local_cache, b.fmt("xcode/{s}-stage", .{m.step})), .{});
        open.addDirectoryArg2(derived.path(b, "Build/Products/Debug/Biblio.app"), .{});
        if (!m.signed) open.addArgs(&.{ terrarium, layer });
        if (mock) |t| open.addDirectoryArg(b.path(b.fmt("core/mock/{t}", .{t})));
        open.has_side_effects = true;
        open.step.dependOn(&xcode.step);
        b.step(m.step, m.about).dependOn(&open.step);
    }

    const terminal = b.addSystemCommand(&.{ zig, "build", "run", "--build-file" });
    terminal.addFileArg(b.path("tui/build.zig"));
    // From the repository's root, so BIBLIO_MOCK may name the fixtures relative to it.
    terminal.setCwd(b.path("."));
    if (mock) |t| terminal.setEnvironmentVariable("BIBLIO_MOCK", b.fmt("core/mock/{t}", .{t}));
    terminal.stdio = .inherit;
    terminal.has_side_effects = true;
    b.step("run-terminal", "Build the terminal app and run it in this terminal").dependOn(&terminal.step);
}
