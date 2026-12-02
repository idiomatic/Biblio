const std = @import("std");

/// zig build           libbiblio (../core) as zig-out/lib/PLATFORM/libbiblio.a, with the BiblioCore
///                     module in zig-out/include, which the Biblio Xcode project links. Xcode runs it
///                     before compiling, with -Dplatform=$PLATFORM_NAME, -Darchs="$ARCHS", and
///                     --prefix in its derived files, so each configuration and platform has its own.
///                     A Debug configuration (CONFIGURATION=Debug, as Xcode sets) builds Zig's Debug,
///                     many times faster to compile; others build ReleaseFast.
/// zig build libs      just the static libraries, one per platform and architecture
///
/// Every step is cached, and installing rewrites only files whose contents changed, so with nothing
/// new Xcode finds the library untouched.
pub fn build(b: *std.Build) void {
    const debug = std.mem.eql(u8, b.graph.environ_map.get("CONFIGURATION") orelse "Release", "Debug");
    const optimize = b.option(std.builtin.OptimizeMode, "optimize", "Optimize mode (default: Debug for Debug, else ReleaseFast)") orelse
        @as(std.builtin.OptimizeMode, if (debug) .Debug else .ReleaseFast);
    const only = b.option(Platform, "platform", "Install only this Xcode platform (PLATFORM_NAME; default: all)");
    const archs = b.option([]const u8, "archs", "Only these architectures, as Xcode's ARCHS (\"arm64 x86_64\"; default: all)");

    const libs_step = b.step("libs", "Build the static libraries for macOS, iOS, and the iOS simulator");
    for (std.enums.values(Platform)) |platform| {
        const install_this = if (only) |p| p == platform else true;
        // One library per Xcode platform, beside the module map Swift imports. Plain files, unlike
        // an XCFramework, need not exist before Xcode plans a build, so a clean build recovers by
        // running this first.
        const lipo = b.addSystemCommand(&.{ "lipo", "-create" });
        var count: usize = 0;
        var last: ?std.Build.LazyPath = null;
        for (platform.archs()) |arch| {
            if (install_this) if (archs) |names| if (!listed(names, arch)) continue;
            const lib = library(b, platform, arch, optimize);
            const install = b.addInstallArtifact(lib, .{ .dest_dir = .{ .override = .{ .custom = b.fmt("libs/{t}-{t}", .{ platform, arch }) } } });
            libs_step.dependOn(&install.step);
            lipo.addFileArg(lib.getEmittedBin());
            last = lib.getEmittedBin();
            count += 1;
        }
        if (!install_this) continue;
        const combined = switch (count) {
            0 => {
                b.getInstallStep().dependOn(&b.addFail(b.fmt("-Darchs names no architecture of {t}", .{platform})).step);
                continue;
            },
            // One architecture (a Debug build's active one) needs no lipo.
            1 => last.?,
            else => blk: {
                lipo.addArg("-output");
                break :blk lipo.addOutputFileArg("libbiblio.a");
            },
        };
        b.getInstallStep().dependOn(&b.addInstallFile(combined, b.fmt("lib/{t}/libbiblio.a", .{platform})).step);
    }
    b.getInstallStep().dependOn(&b.addInstallFile(b.path("../core/include/biblio.h"), "include/biblio.h").step);
    const modulemap = b.addWriteFiles().add("module.modulemap",
        \\module BiblioCore {
        \\    header "biblio.h"
        \\    export *
        \\}
        \\
    );
    b.getInstallStep().dependOn(&b.addInstallFile(modulemap, "include/module.modulemap").step);
}

/// An Apple platform as Xcode names it (`PLATFORM_NAME`).
const Platform = enum {
    macosx,
    iphoneos,
    iphonesimulator,

    fn archs(p: Platform) []const Arch {
        return switch (p) {
            .macosx, .iphonesimulator => &.{ .arm64, .x86_64 },
            .iphoneos => &.{.arm64},
        };
    }
};

/// An architecture as Xcode names it (`ARCHS`).
const Arch = enum {
    arm64,
    x86_64,
};

/// Whether Xcode's space-separated `ARCHS` lists `arch`.
fn listed(names: []const u8, arch: Arch) bool {
    var it = std.mem.tokenizeScalar(u8, names, ' ');
    while (it.next()) |name| if (std.mem.eql(u8, name, @tagName(arch))) return true;
    return false;
}

fn library(b: *std.Build, platform: Platform, arch: Arch, optimize: std.builtin.OptimizeMode) *std.Build.Step.Compile {
    const lib = b.addLibrary(.{
        .name = "biblio",
        .linkage = .static,
        .root_module = b.createModule(.{
            .root_source_file = b.path("../core/src/root.zig"),
            .target = b.resolveTargetQuery(.{
                .cpu_arch = switch (arch) {
                    .arm64 => .aarch64,
                    .x86_64 => .x86_64,
                },
                .os_tag = switch (platform) {
                    .macosx => .macos,
                    .iphoneos, .iphonesimulator => .ios,
                },
                .abi = if (platform == .iphonesimulator) .simulator else null,
            }),
            .optimize = optimize,
            // Apple platforms always have libSystem; on iOS the core's locks use its pthreads.
            .link_libc = true,
        }),
    });
    lib.bundle_compiler_rt = true;
    return lib;
}
