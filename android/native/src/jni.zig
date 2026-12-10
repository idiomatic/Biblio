//! JNI entry points for the Android app's `com.rbrian.biblio.core.Core`, over libbiblio's
//! typed interface.
//!
//! Each operation has its own native method taking Java strings and numbers. Results come back
//! as the app's Kotlin model objects, built here from libbiblio's C structs with each class's
//! primary constructor; failures are thrown as `Core.Failure`. Strings cross as UTF-16 (JNI's
//! "modified UTF-8" differs for characters outside the BMP). The JNIEnv functions are called by
//! their fixed slot in the JNI function table rather than through jni.h.
//!
//! The core's HTTP goes through the app's own stack (`Core.send`, on OkHttp), so the system's
//! and the user's certificate authorities, proxies, and VPNs apply.

const std = @import("std");
const biblio = @import("biblio");
const capi = biblio.capi;

const JNIEnv = *const *const [229]?*const anyopaque;
const jobject = ?*anyopaque;
const jclass = ?*anyopaque;
const jstring = ?*anyopaque;
const jarray = ?*anyopaque;
const jmethodID = ?*anyopaque;
const jlong = i64;
const jint = i32;
const jboolean = u8;

const jvalue = extern union { z: jboolean, i: jint, j: jlong, d: f64, l: jobject };

// Slots in JNINativeInterface (stable since JNI 1.2).
const FindClass = 6;
const Throw = 13;
const ExceptionClear = 17;
const NewGlobalRef = 21;
const DeleteLocalRef = 23;
const NewObjectA = 30;
const GetMethodID = 33;
const CallObjectMethodA = 36;
const CallBooleanMethodA = 39;
const CallIntMethodA = 51;
const GetStaticMethodID = 113;
const CallStaticObjectMethodA = 116;
const NewString = 163;
const GetStringLength = 164;
const GetArrayLength = 171;
const NewObjectArray = 172;
const GetObjectArrayElement = 173;
const SetObjectArrayElement = 174;
const NewByteArray = 176;
const NewIntArray = 179;
const NewDoubleArray = 182;
const GetByteArrayRegion = 200;
const GetIntArrayRegion = 203;
const GetLongArrayRegion = 204;
const SetByteArrayRegion = 208;
const SetIntArrayRegion = 211;
const SetDoubleArrayRegion = 214;
const GetJavaVM = 219;
const GetStringRegion = 220;
const ExceptionCheck = 228;

fn slot(env: JNIEnv, comptime index: usize, comptime F: type) F {
    return @ptrCast(@alignCast(env.*.*[index].?));
}

const gpa = biblio.sync.allocator;

/// A number for a Java int, saturating instead of overflowing.
fn int(v: anytype) jint {
    if (std.math.cast(jint, v)) |n| return n;
    return if (@typeInfo(@TypeOf(v)).int.signedness == .signed and v < 0) std.math.minInt(jint) else std.math.maxInt(jint);
}

/// The native object behind a handle the Kotlin side keeps as a Long.
fn ptr(comptime T: type, handle: jlong) *T {
    return @ptrFromInt(@as(usize, @bitCast(handle)));
}

fn handleFor(p: anytype) jlong {
    return @bitCast(@as(u64, @intFromPtr(p)));
}

// MARK: Clients

/// A core client plus the password it signs in with, which the app decrypts from the
/// Android Keystore when it opens the account.
const Client = struct {
    handle: ?*biblio.Handle,
    mutex: biblio.sync.Mutex = .{},
    password: ?[]u8 = null,

    fn setPassword(c: *Client, password: ?[]const u8) void {
        c.mutex.lock();
        defer c.mutex.unlock();
        if (c.password) |p| {
            std.crypto.secureZero(u8, p);
            gpa.free(p);
        }
        c.password = if (password) |p| gpa.dupe(u8, p) catch null else null;
    }
};

fn passwordFor(ctx: ?*anyopaque, _: [*:0]const u8, _: [*:0]const u8) callconv(.c) ?[*:0]u8 {
    const c: *Client = @ptrCast(@alignCast(ctx.?));
    c.mutex.lock();
    defer c.mutex.unlock();
    const p = c.password orelse return null;
    const out = biblio.biblio_alloc(p.len + 1) orelse return null;
    @memcpy(out[0..p.len], p);
    out[p.len] = 0;
    return @ptrCast(out);
}

fn handleOf(client: jlong) ?*biblio.Handle {
    return if (client == 0) null else ptr(Client, client).handle;
}

fn bytesFromJava(env: JNIEnv, array: jarray, a: std.mem.Allocator) ?[:0]u8 {
    if (array == null) return null;
    const len = slot(env, GetArrayLength, *const fn (JNIEnv, jarray) callconv(.c) jint)(env, array);
    const out = a.allocSentinel(u8, @intCast(@max(len, 0)), 0) catch return null;
    slot(env, GetByteArrayRegion, *const fn (JNIEnv, jarray, jint, jint, [*]u8) callconv(.c) void)(env, array, 0, len, out.ptr);
    return out;
}

/// Core.nativeNewClient(subdomain: ByteArray, username: ByteArray, password: ByteArray?): Long
export fn Java_com_rbrian_biblio_core_Core_nativeNewClient(env: JNIEnv, _: jclass, subdomain: jarray, username: jarray, password: jarray) jlong {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const sd = bytesFromJava(env, subdomain, a) orelse return 0;
    const un = bytesFromJava(env, username, a) orelse return 0;
    const c = gpa.create(Client) catch return 0;
    c.* = .{ .handle = null };
    if (password != null) {
        if (bytesFromJava(env, password, a)) |p| {
            c.setPassword(p);
            std.crypto.secureZero(u8, p);
        }
    }
    c.handle = biblio.biblio_client_new(sd.ptr, un.ptr, passwordFor, c);
    return handleFor(c);
}

/// Core.nativeSetPassword(client: Long, password: ByteArray) — after the password changes.
export fn Java_com_rbrian_biblio_core_Core_nativeSetPassword(env: JNIEnv, _: jclass, client: jlong, password: jarray) void {
    if (client == 0) return;
    const c = ptr(Client, client);
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const p = bytesFromJava(env, password, arena.allocator()) orelse return;
    c.setPassword(p);
    std.crypto.secureZero(u8, p);
}

export fn Java_com_rbrian_biblio_core_Core_nativeFreeClient(_: JNIEnv, _: jclass, client: jlong) void {
    if (client == 0) return;
    const c = ptr(Client, client);
    biblio.biblio_client_free(c.handle);
    c.setPassword(null);
    gpa.destroy(c);
}

// MARK: Transport

/// Sends the core's requests through `Core.send` (OkHttp), so they use the system's and the
/// user's certificate authorities, proxies, and VPNs. The core calls it on the thread that made
/// the call, which is a Java thread; any other thread is attached for the request.
const Transport = struct {
    var vm: ?*const *const [8]?*const anyopaque = null;
    /// Global references and ids, found on the Java thread that installed the transport, since
    /// FindClass on an attached thread doesn't see the app's classes.
    var core: jclass = null;
    var send: jmethodID = null;
    var status: jmethodID = null;
    var headers: jmethodID = null;
    var body: jmethodID = null;

    // Slots in JNIInvokeInterface.
    const AttachCurrentThread = 4;
    const DetachCurrentThread = 5;
    const GetEnv = 6;
    const jni_version_1_6: jint = 0x00010006;

    fn invoke(comptime index: usize, comptime F: type) F {
        return @ptrCast(@alignCast(vm.?.*[index].?));
    }

    fn sendFn(_: ?*anyopaque, req: *const biblio.CRequest, res: *biblio.CResponse) callconv(.c) c_int {
        var env_ptr: ?*anyopaque = null;
        var attached = false;
        if (invoke(GetEnv, *const fn (@TypeOf(vm), *?*anyopaque, jint) callconv(.c) jint)(vm, &env_ptr, jni_version_1_6) != 0) {
            if (invoke(AttachCurrentThread, *const fn (@TypeOf(vm), *?*anyopaque, ?*anyopaque) callconv(.c) jint)(vm, &env_ptr, null) != 0) return 1;
            attached = true;
        }
        defer if (attached) {
            _ = invoke(DetachCurrentThread, *const fn (@TypeOf(vm)) callconv(.c) jint)(vm);
        };
        const env: JNIEnv = @ptrCast(@alignCast(env_ptr.?));
        return if (exchange(env, req, res)) 0 else 1;
    }

    fn exchange(env: JNIEnv, req: *const biblio.CRequest, res: *biblio.CResponse) bool {
        var call = Call.init(env);
        defer call.deinit();
        defer if (call.pending()) slot(env, ExceptionClear, *const fn (JNIEnv) callconv(.c) void)(env);
        // A String[] of alternating header names and values.
        const array = call.stringArrayOf(req.headers[0..req.header_count]) orelse return false;
        defer call.deleteLocal(array);
        const method_s = call.string(std.mem.span(req.method));
        defer call.deleteLocal(method_s);
        const url_s = call.string(std.mem.span(req.url));
        defer call.deleteLocal(url_s);
        const body_a = if (req.body) |b| call.bytes(b[0..req.body_len]) else null;
        defer call.deleteLocal(body_a);
        if (call.pending()) return false;
        var args = [_]jvalue{ .{ .l = method_s }, .{ .l = url_s }, .{ .l = array }, .{ .l = body_a } };
        const response = slot(env, CallStaticObjectMethodA, *const fn (JNIEnv, jclass, jmethodID, [*]const jvalue) callconv(.c) jobject)(env, core, send, &args);
        if (call.pending() or response == null) return false;
        defer call.deleteLocal(response);

        const no_args = [_]jvalue{.{ .j = 0 }};
        const code = slot(env, CallIntMethodA, *const fn (JNIEnv, jobject, jmethodID, [*]const jvalue) callconv(.c) jint)(env, response, status, &no_args);
        const header_text = slot(env, CallObjectMethodA, *const fn (JNIEnv, jobject, jmethodID, [*]const jvalue) callconv(.c) jobject)(env, response, headers, &no_args);
        defer call.deleteLocal(header_text);
        const body_bytes = slot(env, CallObjectMethodA, *const fn (JNIEnv, jobject, jmethodID, [*]const jvalue) callconv(.c) jobject)(env, response, body, &no_args);
        defer call.deleteLocal(body_bytes);
        if (call.pending()) return false;

        const h = call.optStr(header_text) orelse "";
        const b = bytesFromJava(env, body_bytes, call.a()) orelse "";
        if (call.rejected != null) return false;
        const h_span = std.mem.span(h);
        const h_out = biblio.biblio_alloc(@max(h_span.len, 1)) orelse return false;
        @memcpy(h_out[0..h_span.len], h_span);
        const b_out = biblio.biblio_alloc(@max(b.len, 1)) orelse {
            biblio.biblio_free(h_out);
            return false;
        };
        @memcpy(b_out[0..b.len], b);
        res.* = .{ .status = code, .headers = h_out, .headers_len = h_span.len, .body = b_out, .body_len = b.len };
        return true;
    }
};

/// Core.nativeInstallTransport(): routes the core's HTTP through `Core.send`. Call once, before
/// the first client, from a Java thread.
export fn Java_com_rbrian_biblio_core_Core_nativeInstallTransport(env: JNIEnv, core: jclass) void {
    var call = Call.init(env);
    defer call.deinit();
    var vm: ?*anyopaque = null;
    if (slot(env, GetJavaVM, *const fn (JNIEnv, *?*anyopaque) callconv(.c) jint)(env, &vm) != 0 or vm == null) return;
    const response = call.method("com/rbrian/biblio/core/HttpResponse", "getStatus", "()I", false);
    const headers = call.method("com/rbrian/biblio/core/HttpResponse", "getHeaders", "()Ljava/lang/String;", false);
    const body = call.method("com/rbrian/biblio/core/HttpResponse", "getBody", "()[B", false);
    const send = call.method("com/rbrian/biblio/core/Core", "send", "(Ljava/lang/String;Ljava/lang/String;[Ljava/lang/String;[B)Lcom/rbrian/biblio/core/HttpResponse;", true);
    if (response.id == null or headers.id == null or body.id == null or send.id == null) return;
    Transport.vm = @ptrCast(@alignCast(vm));
    Transport.core = slot(env, NewGlobalRef, *const fn (JNIEnv, jobject) callconv(.c) jobject)(env, core);
    Transport.send = send.id;
    Transport.status = response.id;
    Transport.headers = headers.id;
    Transport.body = body.id;
    biblio.biblio_set_transport(Transport.sendFn, null);
}

// MARK: Calls

/// One native call: its arguments' memory, the core's error, and conversions to Java.
const Call = struct {
    env: JNIEnv,
    arena: std.heap.ArenaAllocator,
    err: capi.Error = .{},
    /// Set when an argument couldn't be read (out of memory, or a string with an unpaired
    /// surrogate): the call then throws instead of reaching the core with a wrong argument.
    rejected: ?capi.Result = null,

    fn init(env: JNIEnv) Call {
        return .{ .env = env, .arena = .init(gpa) };
    }

    fn deinit(call: *Call) void {
        capi.biblio_error_clear(&call.err);
        call.arena.deinit();
    }

    fn a(call: *Call) std.mem.Allocator {
        return call.arena.allocator();
    }

    // Arguments

    fn reject(call: *Call, kind: capi.Result) void {
        if (call.rejected == null) call.rejected = kind;
    }

    /// False, having thrown a `Core.Failure`, if an argument couldn't be read.
    fn ready(call: *Call) bool {
        const kind = call.rejected orelse return true;
        call.throwFailure(kind, if (kind == .out_of_memory) "Out of memory." else "Biblio couldn’t read that text.", 0);
        return false;
    }

    /// A Java string as UTF-8; "" for null (Kotlin passes null only where the core takes an
    /// optional string, through `optStr`).
    fn str(call: *Call, s: jstring) [*:0]const u8 {
        return call.optStr(s) orelse "";
    }

    fn optStr(call: *Call, s: jstring) ?[*:0]const u8 {
        if (s == null) return null;
        const env = call.env;
        const len = slot(env, GetStringLength, *const fn (JNIEnv, jstring) callconv(.c) jint)(env, s);
        const units = call.a().alloc(u16, @intCast(@max(len, 0))) catch {
            call.reject(.out_of_memory);
            return null;
        };
        slot(env, GetStringRegion, *const fn (JNIEnv, jstring, jint, jint, [*]u16) callconv(.c) void)(env, s, 0, len, units.ptr);
        const utf8 = std.unicode.utf16LeToUtf8AllocZ(call.a(), units) catch |e| {
            call.reject(if (e == error.OutOfMemory) .out_of_memory else .bad_request);
            return null;
        };
        return utf8.ptr;
    }

    /// A String[] as C strings.
    fn strings(call: *Call, array: jarray) []const [*:0]const u8 {
        if (array == null) return &.{};
        const env = call.env;
        const len = slot(env, GetArrayLength, *const fn (JNIEnv, jarray) callconv(.c) jint)(env, array);
        const out = call.a().alloc([*:0]const u8, @intCast(@max(len, 0))) catch {
            call.reject(.out_of_memory);
            return &.{};
        };
        for (out, 0..) |*s, i| {
            const item = slot(env, GetObjectArrayElement, *const fn (JNIEnv, jarray, jint) callconv(.c) jobject)(env, array, @intCast(i));
            s.* = call.str(item);
            call.deleteLocal(item);
        }
        return out;
    }

    /// Pairs from a String[] of alternating keys and values.
    fn pairs(call: *Call, array: jarray) []const capi.Pair {
        const s = call.strings(array);
        const out = call.a().alloc(capi.Pair, s.len / 2) catch {
            call.reject(.out_of_memory);
            return &.{};
        };
        for (out, 0..) |*p, i| p.* = .{ .key = s[2 * i], .value = s[2 * i + 1] };
        return out;
    }

    /// An int[]'s elements; null for null.
    fn intsFrom(call: *Call, array: jarray) ?[]const i32 {
        if (array == null) return null;
        const env = call.env;
        const len = slot(env, GetArrayLength, *const fn (JNIEnv, jarray) callconv(.c) jint)(env, array);
        const out = call.a().alloc(i32, @intCast(@max(len, 0))) catch {
            call.reject(.out_of_memory);
            return null;
        };
        slot(env, GetIntArrayRegion, *const fn (JNIEnv, jarray, jint, jint, [*]i32) callconv(.c) void)(env, array, 0, len, out.ptr);
        return out;
    }

    /// Borrowed-before indexes from a LongArray of their handles.
    fn indexes(call: *Call, array: jarray) []const *const biblio.borrowed.Index {
        if (array == null) return &.{};
        const env = call.env;
        const len = slot(env, GetArrayLength, *const fn (JNIEnv, jarray) callconv(.c) jint)(env, array);
        const handles = call.a().alloc(i64, @intCast(@max(len, 0))) catch {
            call.reject(.out_of_memory);
            return &.{};
        };
        slot(env, GetLongArrayRegion, *const fn (JNIEnv, jarray, jint, jint, [*]i64) callconv(.c) void)(env, array, 0, len, handles.ptr);
        const out = call.a().alloc(*const biblio.borrowed.Index, handles.len) catch {
            call.reject(.out_of_memory);
            return &.{};
        };
        for (out, handles) |*o, h| o.* = ptr(biblio.borrowed.Index, h);
        return out;
    }

    // Results

    /// Throws the core's error as a `Core.Failure` unless the call succeeded.
    fn check(call: *Call, result: capi.Result) bool {
        if (result == .ok) return true;
        call.throwFailure(result, if (call.err.message) |m| std.mem.span(m) else "Something went wrong.", call.err.status);
        return false;
    }

    fn throwFailure(call: *Call, result: capi.Result, message: []const u8, http_status: c_int) void {
        const env = call.env;
        const kind = call.string(kindName(result));
        const text = call.string(message);
        const status = if (http_status != 0) call.boxed("java/lang/Integer", "(I)Ljava/lang/Integer;", .{ .i = http_status }) else null;
        var args = [_]jvalue{ .{ .l = kind }, .{ .l = text }, .{ .l = status } };
        const m = call.method("com/rbrian/biblio/core/Core$Failure", "<init>", "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/Integer;)V", false);
        const failure = call.new(m, &args);
        for (args) |v| call.deleteLocal(v.l);
        if (failure != null) _ = slot(env, Throw, *const fn (JNIEnv, jobject) callconv(.c) jint)(env, failure);
    }

    /// Runs `f`, a libbiblio function, with `args` (every argument before its result and
    /// error), and returns the result as its Kotlin model (a java.util.List for a plain list
    /// type).
    fn fetch(call: *Call, comptime f: anytype, args: anytype) jobject {
        if (!call.ready()) return null;
        const params = @typeInfo(@TypeOf(f)).@"fn".param_types;
        const T = @typeInfo(@typeInfo(@typeInfo(params[args.len].?).optional.child).pointer.child).optional.child;
        var out: ?T = null;
        const result = @call(.auto, f, args ++ .{ &out, &call.err });
        defer capi.free(out);
        if (!call.check(result)) return null;
        const value = out orelse return null;
        const V = @TypeOf(value.*);
        return if (@hasField(V, "items") and !@hasField(V, "edition_index")) call.list(value.items[0..value.items_count]) else call.object(value.*);
    }

    /// Runs `f`, a libbiblio function that returns only a result, with `args` (every argument
    /// before its error).
    fn perform(call: *Call, comptime f: anytype, args: anytype) void {
        if (!call.ready()) return;
        _ = call.check(@call(.auto, f, args ++ .{&call.err}));
    }

    /// Runs `f`, a libbiblio function returning a string it allocated, as a Java string.
    fn takenFrom(call: *Call, comptime f: anytype, args: anytype) jstring {
        if (!call.ready()) return null;
        return call.taken(@call(.auto, f, args));
    }

    /// Looks up a class's method once (on the calling Java thread, so FindClass sees the app's
    /// class loader) and keeps it.
    fn method(call: *Call, comptime class: [:0]const u8, comptime name: [:0]const u8, comptime sig: [:0]const u8, comptime static: bool) Method {
        // Naming the method makes a separate cache for each one.
        const Cache = struct {
            const key = class ++ "." ++ name ++ sig ++ (if (static) " static" else "");
            var value: Method = .{ .class = null, .id = null };
        };
        method_lock.lock();
        defer method_lock.unlock();
        if (Cache.value.id != null or call.pending()) return Cache.value;
        const env = call.env;
        const local = slot(env, FindClass, *const fn (JNIEnv, [*:0]const u8) callconv(.c) jclass)(env, class.ptr);
        if (local == null) return Cache.value;
        defer call.deleteLocal(local);
        const lookup = slot(env, if (static) GetStaticMethodID else GetMethodID, *const fn (JNIEnv, jclass, [*:0]const u8, [*:0]const u8) callconv(.c) jmethodID);
        const id = lookup(env, local, name.ptr, sig.ptr);
        if (id == null) return Cache.value;
        Cache.value = .{ .class = slot(env, NewGlobalRef, *const fn (JNIEnv, jobject) callconv(.c) jobject)(env, local), .id = id };
        return Cache.value;
    }

    fn pending(call: *Call) bool {
        return slot(call.env, ExceptionCheck, *const fn (JNIEnv) callconv(.c) jboolean)(call.env) != 0;
    }

    fn deleteLocal(call: *Call, ref: jobject) void {
        if (ref != null) slot(call.env, DeleteLocalRef, *const fn (JNIEnv, jobject) callconv(.c) void)(call.env, ref);
    }

    fn new(call: *Call, m: Method, args: [*]const jvalue) jobject {
        if (m.class == null or m.id == null or call.pending()) return null;
        return slot(call.env, NewObjectA, *const fn (JNIEnv, jclass, jmethodID, [*]const jvalue) callconv(.c) jobject)(call.env, m.class, m.id, args);
    }

    fn string(call: *Call, s: []const u8) jstring {
        if (call.pending()) return null;
        const units = std.unicode.utf8ToUtf16LeAlloc(call.a(), s) catch call.a().alloc(u16, 0) catch return null;
        return slot(call.env, NewString, *const fn (JNIEnv, [*]const u16, jint) callconv(.c) jstring)(call.env, units.ptr, int(units.len));
    }

    /// A string the core allocated, as a Java string (null for NULL); frees it.
    fn taken(call: *Call, s: ?[*:0]u8) jstring {
        const p = s orelse return null;
        defer biblio.biblio_free(p);
        return call.string(std.mem.span(p));
    }

    fn optString(call: *Call, s: ?[*:0]const u8) jstring {
        return if (s) |p| call.string(std.mem.span(p)) else null;
    }

    fn boxed(call: *Call, comptime class: [:0]const u8, comptime sig: [:0]const u8, v: jvalue) jobject {
        const m = call.method(class, "valueOf", sig, true);
        if (m.class == null or m.id == null or call.pending()) return null;
        var args = [_]jvalue{v};
        return slot(call.env, CallStaticObjectMethodA, *const fn (JNIEnv, jclass, jmethodID, [*]const jvalue) callconv(.c) jobject)(call.env, m.class, m.id, &args);
    }

    fn doubles(call: *Call, values: []const f64) jarray {
        const env = call.env;
        const array = slot(env, NewDoubleArray, *const fn (JNIEnv, jint) callconv(.c) jarray)(env, int(values.len));
        if (array == null) return null;
        slot(env, SetDoubleArrayRegion, *const fn (JNIEnv, jarray, jint, jint, [*]const f64) callconv(.c) void)(env, array, 0, int(values.len), values.ptr);
        return array;
    }

    fn ints(call: *Call, values: []const i32) jarray {
        const env = call.env;
        const array = slot(env, NewIntArray, *const fn (JNIEnv, jint) callconv(.c) jarray)(env, int(values.len));
        if (array == null) return null;
        slot(env, SetIntArrayRegion, *const fn (JNIEnv, jarray, jint, jint, [*]const i32) callconv(.c) void)(env, array, 0, int(values.len), values.ptr);
        return array;
    }

    fn bytes(call: *Call, values: []const u8) jarray {
        const env = call.env;
        const array = slot(env, NewByteArray, *const fn (JNIEnv, jint) callconv(.c) jarray)(env, int(values.len));
        if (array == null) return null;
        slot(env, SetByteArrayRegion, *const fn (JNIEnv, jarray, jint, jint, [*]const u8) callconv(.c) void)(env, array, 0, int(values.len), values.ptr);
        return array;
    }

    /// A String[] of the headers' alternating names and values; null if it couldn't be made.
    fn stringArrayOf(call: *Call, values: []const biblio.CHeader) jarray {
        const env = call.env;
        const string_class = slot(env, FindClass, *const fn (JNIEnv, [*:0]const u8) callconv(.c) jclass)(env, "java/lang/String");
        if (string_class == null) return null;
        defer call.deleteLocal(string_class);
        const array = slot(env, NewObjectArray, *const fn (JNIEnv, jint, jclass, jobject) callconv(.c) jarray)(env, int(2 * values.len), string_class, null);
        if (array == null) return null;
        for (values, 0..) |v, i| {
            for ([_][*:0]const u8{ v.name, v.value }, 0..) |text, k| {
                const item = call.string(std.mem.span(text));
                if (item == null) {
                    call.deleteLocal(array);
                    return null;
                }
                slot(env, SetObjectArrayElement, *const fn (JNIEnv, jarray, jint, jobject) callconv(.c) void)(env, array, int(2 * i + k), item);
                call.deleteLocal(item);
            }
        }
        return array;
    }

    /// A java.util.ArrayList of converted items.
    fn list(call: *Call, values: anytype) jobject {
        var size = [_]jvalue{.{ .i = int(values.len) }};
        const out = call.new(call.method("java/util/ArrayList", "<init>", "(I)V", false), &size) orelse return null;
        const add = call.method("java/util/ArrayList", "add", "(Ljava/lang/Object;)Z", false);
        for (values) |v| {
            const item = call.object(v);
            var args = [_]jvalue{.{ .l = item }};
            if (!call.pending()) _ = slot(call.env, CallBooleanMethodA, *const fn (JNIEnv, jobject, jmethodID, [*]const jvalue) callconv(.c) jboolean)(call.env, out, add.id, &args);
            call.deleteLocal(item);
        }
        return out;
    }

    /// A java.util.HashMap of the library's labels.
    fn map(call: *Call, values: []const capi.Pair) jobject {
        var size = [_]jvalue{.{ .i = int(values.len) }};
        const out = call.new(call.method("java/util/HashMap", "<init>", "(I)V", false), &size) orelse return null;
        const put = call.method("java/util/HashMap", "put", "(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;", false);
        for (values) |p| {
            var args = [_]jvalue{ .{ .l = call.string(std.mem.span(p.key)) }, .{ .l = call.string(std.mem.span(p.value)) } };
            if (!call.pending()) call.deleteLocal(slot(call.env, CallObjectMethodA, *const fn (JNIEnv, jobject, jmethodID, [*]const jvalue) callconv(.c) jobject)(call.env, out, put.id, &args));
            for (args) |v| call.deleteLocal(v.l);
        }
        return out;
    }

    /// The Kotlin model for a libbiblio struct (a string for C strings), built with its primary
    /// constructor, whose parameters follow the struct's fields.
    fn object(call: *Call, value: anytype) jobject {
        const T = @TypeOf(value);
        if (T == [*:0]const u8) return call.string(std.mem.span(value));
        const info = @typeInfo(T).@"struct";
        var args: [parameterCount(T)]jvalue = undefined;
        var locals: [args.len]jobject = @splat(null);
        var i: usize = 0;
        inline for (info.field_names, info.field_types) |name, F| {
            if (comptime !isParameter(T, name)) continue;
            const v = @field(value, name);
            if (F == [*:0]const u8) {
                locals[i] = call.string(std.mem.span(v));
                args[i] = .{ .l = locals[i] };
            } else if (F == ?[*:0]const u8) {
                locals[i] = call.optString(v);
                args[i] = .{ .l = locals[i] };
            } else if (F == bool and @hasField(T, "has_" ++ name)) {
                locals[i] = if (@field(value, "has_" ++ name)) call.boxed("java/lang/Boolean", "(Z)Ljava/lang/Boolean;", .{ .z = @intFromBool(v) }) else null;
                args[i] = .{ .l = locals[i] };
            } else if (F == bool) {
                args[i] = .{ .z = @intFromBool(v) };
            } else if (F == i64 and @hasField(T, "has_" ++ name)) {
                locals[i] = if (@field(value, "has_" ++ name)) call.boxed("java/lang/Integer", "(I)Ljava/lang/Integer;", .{ .i = int(v) }) else null;
                args[i] = .{ .l = locals[i] };
            } else if (F == i64) {
                args[i] = if (comptime isLong(name)) .{ .j = v } else .{ .i = int(v) };
            } else if (F == [*]const capi.Pair) {
                locals[i] = call.map(v[0..@field(value, name ++ "_count")]);
                args[i] = .{ .l = locals[i] };
            } else if (@typeInfo(F) == .pointer) {
                // An array with a `<name>_count`.
                locals[i] = call.list(v[0..@field(value, name ++ "_count")]);
                args[i] = .{ .l = locals[i] };
            } else if (@typeInfo(F) == .optional) {
                locals[i] = if (v) |p| call.object(p.*) else null;
                args[i] = .{ .l = locals[i] };
            } else {
                locals[i] = call.object(v);
                args[i] = .{ .l = locals[i] };
            }
            i += 1;
        }
        defer for (locals) |l| call.deleteLocal(l);
        return call.new(call.method(className(T), "<init>", constructor(T), false), &args);
    }

    /// A `Borrowed(sameFormat, format, count, lastCheckout, lastReturned)` for a match (copying
    /// the strings, which the index owns).
    fn borrowed(call: *Call, b: capi.BorrowedResult) jobject {
        var args = [_]jvalue{
            .{ .z = @intFromBool(b.match == .same) },
            .{ .l = call.string(if (b.format) |f| std.mem.span(f) else "") },
            .{ .i = int(b.count) },
            .{ .l = call.optString(b.last_checkout) },
            .{ .l = call.optString(b.last_returned) },
        };
        defer for ([_]usize{ 1, 3, 4 }) |i| call.deleteLocal(args[i].l);
        return call.new(call.method("com/rbrian/biblio/core/Borrowed", "<init>", borrowed_constructor, false), &args);
    }
};

/// The JVM signature of `Borrowed`'s primary constructor.
const borrowed_constructor = "(ZLjava/lang/String;ILjava/lang/String;Ljava/lang/String;)V";

/// The Kotlin model class (in com.rbrian.biblio.core) for each libbiblio struct.
fn className(comptime T: type) [:0]const u8 {
    const names = .{
        .{ capi.Bib, "Bib" },                     .{ capi.Hold, "Hold" },                   .{ capi.Checkout, "Checkout" },
        .{ capi.HistoryEntry, "HistoryEntry" },   .{ capi.AccountStatus, "AccountStatus" }, .{ capi.ListEntry, "ListEntry" },
        .{ capi.FacetValue, "FacetValue" },       .{ capi.Facet, "Facet" },                 .{ capi.ListPage, "ListPage" },
        .{ capi.Copy, "CopyAvailability" },       .{ capi.DetailField, "DetailField" },     .{ capi.Location, "Location" },
        .{ capi.Patron, "Patron" },               .{ capi.LibraryInfo, "LibraryInfo" },     .{ capi.DirectoryEntry, "DirectoryEntry" },
        .{ capi.DirectoryPage, "DirectoryPage" }, .{ capi.Refusal, "Refusal" },             .{ capi.DetailList, "DetailList" },
    };
    inline for (names) |n| if (n[0] == T) return "com/rbrian/biblio/core/" ++ n[1];
    @compileError("no Kotlin model for " ++ @typeName(T));
}

/// Fields that become constructor parameters: not `owner`, `has_…` or `…_count`, which
/// describe other fields.
fn isParameter(comptime T: type, comptime name: []const u8) bool {
    _ = T;
    return !std.mem.eql(u8, name, "owner") and !std.mem.startsWith(u8, name, "has_") and !std.mem.endsWith(u8, name, "_count");
}

fn parameterCount(comptime T: type) usize {
    var n: usize = 0;
    for (@typeInfo(T).@"struct".field_names) |name| {
        if (isParameter(T, name)) n += 1;
    }
    return n;
}

/// Kotlin `Long` fields; other integers are `Int`.
fn isLong(comptime name: []const u8) bool {
    return std.mem.eql(u8, name, "user_id") or std.mem.eql(u8, name, "account_id");
}

/// The JVM signature of the model's primary constructor (call at comptime).
fn constructor(comptime T: type) [:0]const u8 {
    const info = @typeInfo(T).@"struct";
    var sig: []const u8 = "(";
    for (info.field_names, info.field_types) |name, F| {
        if (!isParameter(T, name)) continue;
        const has = @hasField(T, "has_" ++ name);
        sig = sig ++ if (F == [*:0]const u8 or F == ?[*:0]const u8)
            "Ljava/lang/String;"
        else if (F == bool)
            (if (has) "Ljava/lang/Boolean;" else "Z")
        else if (F == i64)
            (if (has) "Ljava/lang/Integer;" else if (isLong(name)) "J" else "I")
        else if (F == [*]const capi.Pair)
            "Ljava/util/Map;"
        else if (@typeInfo(F) == .pointer)
            "Ljava/util/List;"
        else if (@typeInfo(F) == .optional)
            "L" ++ className(@typeInfo(@typeInfo(F).optional.child).pointer.child) ++ ";"
        else
            "L" ++ className(F) ++ ";";
    }
    return sig ++ ")V";
}

/// A Java class and one of its methods, looked up once and kept for the life of the app.
const Method = struct { class: jclass, id: jmethodID };

var method_lock: biblio.sync.Mutex = .{};

fn kindName(result: capi.Result) []const u8 {
    return switch (result) {
        .ok => "ok",
        .sign_in_required => "signInRequired",
        .missing_credentials => "missingCredentials",
        .login_failed => "loginFailed",
        .http => "http",
        .network => "network",
        .unexpected => "unexpected",
        .not_a_library => "notALibrary",
        .bad_request => "badRequest",
        .out_of_memory => "outOfMemory",
        .hold_limit => "holdLimit",
    };
}

// MARK: Library operations (no client)

/// Core.nativeLibraryInfo(subdomain: String): LibraryInfo
export fn Java_com_rbrian_biblio_core_Core_nativeLibraryInfo(env: JNIEnv, _: jclass, subdomain: jstring) jobject {
    var call = Call.init(env);
    defer call.deinit();
    return call.fetch(capi.biblio_library_info, .{call.str(subdomain)});
}

/// Core.nativeDirectoryPage(url: String?): DirectoryPage
export fn Java_com_rbrian_biblio_core_Core_nativeDirectoryPage(env: JNIEnv, _: jclass, url: jstring) jobject {
    var call = Call.init(env);
    defer call.deinit();
    return call.fetch(capi.biblio_directory_page, .{call.optStr(url)});
}

/// Core.nativeResolveSubdomain(name: String, website: String?): String?
export fn Java_com_rbrian_biblio_core_Core_nativeResolveSubdomain(env: JNIEnv, _: jclass, name: jstring, website: jstring) jstring {
    var call = Call.init(env);
    defer call.deinit();
    return call.takenFrom(capi.biblio_resolve_subdomain, .{ call.str(name), call.optStr(website) });
}

/// Core.nativeSubdomainFrom(input: String): String?
export fn Java_com_rbrian_biblio_core_Core_nativeSubdomainFrom(env: JNIEnv, _: jclass, input: jstring) jstring {
    var call = Call.init(env);
    defer call.deinit();
    return call.takenFrom(capi.biblio_subdomain_from, .{call.str(input)});
}

/// Core.nativeFormatName(code: String, labels: Array<String>): String — labels alternate keys and values.
export fn Java_com_rbrian_biblio_core_Core_nativeFormatName(env: JNIEnv, _: jclass, code: jstring, labels: jarray) jstring {
    var call = Call.init(env);
    defer call.deinit();
    const pairs = call.pairs(labels);
    return call.takenFrom(capi.biblio_format_name, .{ call.str(code), pairs.ptr, pairs.len });
}

/// Core.nativeSortName(id: String, labels: Array<String>): String
export fn Java_com_rbrian_biblio_core_Core_nativeSortName(env: JNIEnv, _: jclass, id: jstring, labels: jarray) jstring {
    var call = Call.init(env);
    defer call.deinit();
    const pairs = call.pairs(labels);
    return call.takenFrom(capi.biblio_sort_name, .{ call.str(id), pairs.ptr, pairs.len });
}

/// Core.nativeFormatCodes(): String — the formats with built-in names, for format pickers, one
/// per line.
export fn Java_com_rbrian_biblio_core_Core_nativeFormatCodes(env: JNIEnv, _: jclass) jstring {
    var call = Call.init(env);
    defer call.deinit();
    var count: usize = 0;
    const codes = capi.biblio_format_codes(&count);
    var text: std.ArrayList(u8) = .empty;
    for (codes[0..count]) |c| {
        text.appendSlice(call.a(), std.mem.span(c)) catch return null;
        text.append(call.a(), '\n') catch return null;
    }
    return call.string(text.items);
}

/// Core.nativeFormatIsRefined(code: String): Boolean — a format searches filter on locally.
export fn Java_com_rbrian_biblio_core_Core_nativeFormatIsRefined(env: JNIEnv, _: jclass, code: jstring) jboolean {
    var call = Call.init(env);
    defer call.deinit();
    const c = call.str(code);
    if (!call.ready()) return 0;
    return @intFromBool(capi.biblio_format_is_refined(c));
}

/// Core.nativeReadableTint(hex: String, dark: Boolean): String? — the brand color at 4.5:1
/// contrast with a light or dark bar.
export fn Java_com_rbrian_biblio_core_Core_nativeReadableTint(env: JNIEnv, _: jclass, hex: jstring, dark: jboolean) jstring {
    var call = Call.init(env);
    defer call.deinit();
    return call.takenFrom(capi.biblio_readable_tint, .{ call.str(hex), dark != 0 });
}

/// Core.nativeYear(date: String): String? — the year a publication date names, else the date.
export fn Java_com_rbrian_biblio_core_Core_nativeYear(env: JNIEnv, _: jclass, date: jstring) jstring {
    var call = Call.init(env);
    defer call.deinit();
    return call.takenFrom(capi.biblio_year, .{call.optStr(date)});
}

/// Core.nativeHoldStatusRank(status: String?): Int — 0 ready, 1 in transit, 2 waiting, 3 paused.
export fn Java_com_rbrian_biblio_core_Core_nativeHoldStatusRank(env: JNIEnv, _: jclass, status: jstring) jint {
    var call = Call.init(env);
    defer call.deinit();
    const s = call.optStr(status);
    if (!call.ready()) return 2;
    return @backingInt(capi.biblio_hold_status_rank(s));
}

/// Core.nativeHoldStatusName(status: String?): String — "Ready for pickup", "In transit", "On
/// hold", or "Paused".
export fn Java_com_rbrian_biblio_core_Core_nativeHoldStatusName(env: JNIEnv, _: jclass, status: jstring) jstring {
    var call = Call.init(env);
    defer call.deinit();
    const s = call.optStr(status);
    if (!call.ready()) return null;
    return call.string(std.mem.span(capi.biblio_hold_status_name(s)));
}

/// Core.nativeVersion(): String — the core's version.
export fn Java_com_rbrian_biblio_core_Core_nativeVersion(env: JNIEnv, _: jclass) jstring {
    var call = Call.init(env);
    defer call.deinit();
    return call.string(std.mem.span(biblio.biblio_version()));
}

/// Core.nativeIncidents(): String? — server throttling and failures since launch, as JSON.
export fn Java_com_rbrian_biblio_core_Core_nativeIncidents(env: JNIEnv, _: jclass) jstring {
    var call = Call.init(env);
    defer call.deinit();
    return call.taken(capi.biblio_incidents());
}

/// Core.nativeBarcode(value: String, code128: Boolean): DoubleArray?
export fn Java_com_rbrian_biblio_core_Core_nativeBarcode(env: JNIEnv, _: jclass, value: jstring, code128: jboolean) jarray {
    var call = Call.init(env);
    defer call.deinit();
    const v = call.str(value);
    if (!call.ready()) return null;
    var count: usize = 0;
    const widths = capi.biblio_barcode(v, if (code128 != 0) .code128 else .codabar, &count) orelse return null;
    defer biblio.biblio_free(widths);
    return call.doubles(widths[0..count]);
}

/// Core.nativeLibraryIcon(website: String?, subdomain: String?, logo: String?): ByteArray? —
/// the icon's kind (1 square, 2 logo) as the first byte, then the image; null if none.
export fn Java_com_rbrian_biblio_core_Core_nativeLibraryIcon(env: JNIEnv, _: jclass, website: jstring, subdomain: jstring, logo: jstring) jarray {
    var call = Call.init(env);
    defer call.deinit();
    var data: ?[*]u8 = null;
    var len: usize = 0;
    const site = call.optStr(website);
    const sub = call.optStr(subdomain);
    const logo_url = call.optStr(logo);
    if (!call.ready()) return null;
    const kind = capi.biblio_library_icon(site, sub, logo_url, &data, &len);
    defer if (data) |d| biblio.biblio_free(d);
    const image = data orelse return null;
    const out = call.a().alloc(u8, len + 1) catch return null;
    out[0] = @intCast(@backingInt(kind));
    @memcpy(out[1..], image[0..len]);
    return call.bytes(out);
}

/// Core.nativeLogoBounds(pixels: ByteArray, width: Int, height: Int, stride: Int, channels: Int): IntArray?
export fn Java_com_rbrian_biblio_core_Core_nativeLogoBounds(env: JNIEnv, _: jclass, pixels: jarray, width: jint, height: jint, stride: jint, channels: jint) jarray {
    var call = Call.init(env);
    defer call.deinit();
    const p = bytesFromJava(env, pixels, call.a()) orelse return null;
    if (width <= 0 or height <= 0 or stride <= 0 or channels <= 0) return null;
    const w: usize = @intCast(width);
    const h: usize = @intCast(height);
    const st: usize = @intCast(stride);
    const ch: usize = @intCast(channels);
    if (p.len < (h - 1) * st + w * ch) return null;
    var b: [4]usize = undefined;
    if (!capi.biblio_logo_bounds(p.ptr, w, h, st, ch, &b)) return null;
    return call.ints(&.{ int(b[0]), int(b[1]), int(b[2]), int(b[3]) });
}

// MARK: Item lists

/// The core's item list (`biblio_list_*`): paging, sorting and filtering, shared with the other
/// apps. The Kotlin side owns a list's handle and uses it from one thread (the main thread), as
/// the core requires; pages are fetched elsewhere and handed to `nativeListApply`.
const List = biblio.item_list.List;

fn listOf(handle: jlong) *List {
    return ptr(List, handle);
}

/// Core.nativeListNew(kind: Int): Long — 0 search, 1 holds, 2 checkouts, 3 history.
export fn Java_com_rbrian_biblio_core_Core_nativeListNew(_: JNIEnv, _: jclass, kind: jint) jlong {
    const list = capi.biblio_list_new(@fromBackingInt(@intCast(kind))) orelse return 0;
    return handleFor(list);
}

export fn Java_com_rbrian_biblio_core_Core_nativeListFree(_: JNIEnv, _: jclass, list: jlong) void {
    if (list != 0) capi.biblio_list_free(listOf(list));
}

/// Core.nativeListState(list: Long): IntArray — total, pages, loaded, hasMore, loading,
/// refreshing, background (the last five 0 or 1).
export fn Java_com_rbrian_biblio_core_Core_nativeListState(env: JNIEnv, _: jclass, list: jlong) jarray {
    var call = Call.init(env);
    defer call.deinit();
    const s = capi.biblio_list_state(listOf(list));
    return call.ints(&.{
        int(s.total),
        int(s.pages),
        @intFromBool(s.loaded),
        @intFromBool(s.has_more),
        @intFromBool(s.loading),
        @intFromBool(s.refreshing),
        @intFromBool(s.background),
    });
}

export fn Java_com_rbrian_biblio_core_Core_nativeListGeneration(_: JNIEnv, _: jclass, list: jlong) jlong {
    return @bitCast(capi.biblio_list_state(listOf(list)).generation);
}

/// Core.nativeListReload(list: Long, keepContent: Boolean): Long — the new generation.
export fn Java_com_rbrian_biblio_core_Core_nativeListReload(_: JNIEnv, _: jclass, list: jlong, keep_content: jboolean) jlong {
    return @bitCast(capi.biblio_list_reload(listOf(list), keep_content != 0));
}

export fn Java_com_rbrian_biblio_core_Core_nativeListBeginRefresh(_: JNIEnv, _: jclass, list: jlong) void {
    capi.biblio_list_begin_refresh(listOf(list));
}

export fn Java_com_rbrian_biblio_core_Core_nativeListClear(_: JNIEnv, _: jclass, list: jlong) void {
    capi.biblio_list_clear(listOf(list));
}

/// Core.nativeListApply(list, generation, page, ids, titles, formats, libraryFormats, authors,
/// holdStatuses, dates, numbers, total, pageSize, nowMs): Boolean — `libraryFormats` holds each
/// item's library format code, `authors` its first author, `holdStatuses` its hold's status, and
/// `dates` its checkout's due date or, in history, the day it was borrowed (else returned), as
/// YYYY-MM-DD ("" for none); `numbers` holds three ints per item: held copies, server index, and
/// flags (1 hold, 2 ready for pickup, 4 on order).
export fn Java_com_rbrian_biblio_core_Core_nativeListApply(
    env: JNIEnv,
    _: jclass,
    list: jlong,
    generation: jlong,
    page: jint,
    ids: jarray,
    titles: jarray,
    formats: jarray,
    library_formats: jarray,
    authors: jarray,
    hold_statuses: jarray,
    due_dates: jarray,
    numbers: jarray,
    total: jint,
    page_size: jint,
    now_ms: jlong,
) jboolean {
    var call = Call.init(env);
    defer call.deinit();
    const id_s = call.strings(ids);
    const title_s = call.strings(titles);
    const format_s = call.strings(formats);
    const library_s = call.strings(library_formats);
    const author_s = call.strings(authors);
    const status_s = call.strings(hold_statuses);
    const due_s = call.strings(due_dates);
    const num = call.intsFrom(numbers) orelse return 0;
    if (!call.ready()) return 0;
    const n = id_s.len;
    if (title_s.len != n or format_s.len != n or library_s.len != n or author_s.len != n or status_s.len != n or due_s.len != n or num.len != 3 * n) return 0;
    const items = call.a().alloc(capi.ListItem, n) catch {
        call.reject(.out_of_memory);
        _ = call.ready();
        return 0;
    };
    for (items, 0..) |*it, i| {
        const is_hold = num[3 * i + 2] & 1 != 0;
        it.* = .{
            .id = id_s[i],
            .title = title_s[i],
            .format = format_s[i],
            .held_copies = num[3 * i],
            .server_index = num[3 * i + 1],
            .is_hold = is_hold,
            .ready = num[3 * i + 2] & 2 != 0,
            .on_order = num[3 * i + 2] & 4 != 0,
            .due_day = biblio.item_list.dayNumber(std.mem.span(due_s[i])),
            .status_rank = if (is_hold) @intCast(@backingInt(capi.biblio_hold_status_rank(status_s[i]))) else 0,
            .author = author_s[i],
        };
    }
    const libs = call.a().alloc(?[*:0]const u8, n) catch {
        call.reject(.out_of_memory);
        _ = call.ready();
        return 0;
    };
    for (libs, library_s) |*l, f| l.* = if (f[0] == 0) null else f;
    return @intFromBool(capi.biblio_list_apply_formats(listOf(list), @bitCast(generation), page, items.ptr, libs.ptr, n, total, page_size, now_ms));
}

export fn Java_com_rbrian_biblio_core_Core_nativeListFail(_: JNIEnv, _: jclass, list: jlong, generation: jlong, page: jint) jboolean {
    return @intFromBool(capi.biblio_list_fail(listOf(list), @bitCast(generation), page));
}

export fn Java_com_rbrian_biblio_core_Core_nativeListRequest(_: JNIEnv, _: jclass, list: jlong, page: jint) jboolean {
    return @intFromBool(capi.biblio_list_request(listOf(list), page));
}

export fn Java_com_rbrian_biblio_core_Core_nativeListIsStale(_: JNIEnv, _: jclass, list: jlong, now_ms: jlong) jboolean {
    return @intFromBool(capi.biblio_list_is_stale(listOf(list), now_ms));
}

/// Core.nativeListItemAppeared(list, position): Int — a page to prefetch, or 0.
export fn Java_com_rbrian_biblio_core_Core_nativeListItemAppeared(_: JNIEnv, _: jclass, list: jlong, position: jint) jint {
    return int(capi.biblio_list_item_appeared(listOf(list), position));
}

export fn Java_com_rbrian_biblio_core_Core_nativeListPlaceholderAppeared(_: JNIEnv, _: jclass, list: jlong, position: jint) void {
    capi.biblio_list_placeholder_appeared(listOf(list), position);
}

export fn Java_com_rbrian_biblio_core_Core_nativeListPlaceholderDisappeared(_: JNIEnv, _: jclass, list: jlong, position: jint) void {
    capi.biblio_list_placeholder_disappeared(listOf(list), position);
}

/// Core.nativeListTakeVisibleRequests(list): IntArray — pages to fetch now.
export fn Java_com_rbrian_biblio_core_Core_nativeListTakeVisibleRequests(env: JNIEnv, _: jclass, list: jlong) jarray {
    var call = Call.init(env);
    defer call.deinit();
    var pages: [64]i64 = undefined;
    const n = capi.biblio_list_take_visible_requests(listOf(list), &pages, pages.len);
    const out = call.a().alloc(i32, n) catch return null;
    for (out, pages[0..n]) |*o, p| o.* = int(p);
    return call.ints(out);
}

export fn Java_com_rbrian_biblio_core_Core_nativeListNeedsAllPages(_: JNIEnv, _: jclass, list: jlong) jboolean {
    return @intFromBool(capi.biblio_list_needs_all_pages(listOf(list)));
}

export fn Java_com_rbrian_biblio_core_Core_nativeListWantsAllPages(_: JNIEnv, _: jclass, list: jlong) jboolean {
    return @intFromBool(capi.biblio_list_wants_all_pages(listOf(list)));
}

export fn Java_com_rbrian_biblio_core_Core_nativeListBeginBackground(_: JNIEnv, _: jclass, list: jlong) jboolean {
    return @intFromBool(capi.biblio_list_begin_background(listOf(list)));
}

export fn Java_com_rbrian_biblio_core_Core_nativeListNextBackgroundPage(_: JNIEnv, _: jclass, list: jlong) jint {
    return int(capi.biblio_list_next_background_page(listOf(list)));
}

export fn Java_com_rbrian_biblio_core_Core_nativeListEndBackground(_: JNIEnv, _: jclass, list: jlong) void {
    capi.biblio_list_end_background(listOf(list));
}

/// Core.nativeListSetSort(list, sort): 0 server, 1 people waiting, 2 title.
export fn Java_com_rbrian_biblio_core_Core_nativeListSetSort(_: JNIEnv, _: jclass, list: jlong, sort: jint) void {
    capi.biblio_list_set_sort(listOf(list), @fromBackingInt(@intCast(sort)));
}

export fn Java_com_rbrian_biblio_core_Core_nativeListSetFormat(env: JNIEnv, _: jclass, list: jlong, format: jstring) void {
    var call = Call.init(env);
    defer call.deinit();
    const f = call.optStr(format);
    if (!call.ready()) return;
    capi.biblio_list_set_format(listOf(list), f);
}

/// Core.nativeListSetHoldFilter(list, filter): 0 none, 1 ready, 2 not ready, 3 on order.
export fn Java_com_rbrian_biblio_core_Core_nativeListSetHoldFilter(_: JNIEnv, _: jclass, list: jlong, filter: jint) void {
    capi.biblio_list_set_hold_filter(listOf(list), @fromBackingInt(@intCast(filter)));
}

export fn Java_com_rbrian_biblio_core_Core_nativeListRemove(env: JNIEnv, _: jclass, list: jlong, ids: jarray) jint {
    var call = Call.init(env);
    defer call.deinit();
    const s = call.strings(ids);
    if (!call.ready() or s.len == 0) return 0;
    return int(capi.biblio_list_remove(listOf(list), s.ptr, s.len));
}

export fn Java_com_rbrian_biblio_core_Core_nativeListHoldCount(_: JNIEnv, _: jclass, list: jlong, filter: jint) jint {
    return int(capi.biblio_list_hold_count(listOf(list), @fromBackingInt(@intCast(filter))));
}

/// Core.nativeListRowPositions(list): IntArray — each row's server position.
export fn Java_com_rbrian_biblio_core_Core_nativeListRowPositions(env: JNIEnv, _: jclass, list: jlong) jarray {
    var call = Call.init(env);
    defer call.deinit();
    var n: usize = 0;
    const rows = capi.biblio_list_rows(listOf(list), &n);
    const out = call.a().alloc(i32, n) catch return null;
    for (out, rows[0..n]) |*o, r| o.* = int(r.position);
    return call.ints(out);
}

/// Core.nativeListRowIds(list): String — each row's item id on its own line, empty for a
/// placeholder (ids hold no line breaks).
export fn Java_com_rbrian_biblio_core_Core_nativeListRowIds(env: JNIEnv, _: jclass, list: jlong) jstring {
    var call = Call.init(env);
    defer call.deinit();
    var n: usize = 0;
    const rows = capi.biblio_list_rows(listOf(list), &n);
    var text: std.ArrayList(u8) = .empty;
    for (rows[0..n]) |r| {
        if (r.id) |id| text.appendSlice(call.a(), std.mem.span(id)) catch return null;
        text.append(call.a(), '\n') catch return null;
    }
    return call.string(text.items);
}

/// Core.nativeListFormats(list): String — a line "format<TAB>count" per format, most common first.
export fn Java_com_rbrian_biblio_core_Core_nativeListFormats(env: JNIEnv, _: jclass, list: jlong) jstring {
    var call = Call.init(env);
    defer call.deinit();
    var n: usize = 0;
    const formats = capi.biblio_list_formats(listOf(list), &n);
    var text: std.ArrayList(u8) = .empty;
    for (formats[0..n]) |f| {
        const line = std.fmt.allocPrint(call.a(), "{s}\t{d}\n", .{ std.mem.span(f.format), f.count }) catch return null;
        text.appendSlice(call.a(), line) catch return null;
    }
    return call.string(text.items);
}

/// Core.nativeListFormatFacetCounts(list, values: Array<String>, counts: IntArray): IntArray — a
/// search's FORMAT facet counts, exact for refined formats (-1, unknown) once every item is loaded.
export fn Java_com_rbrian_biblio_core_Core_nativeListFormatFacetCounts(env: JNIEnv, _: jclass, list: jlong, values: jarray, counts: jarray) jarray {
    var call = Call.init(env);
    defer call.deinit();
    const v = call.strings(values);
    const c = call.intsFrom(counts) orelse return null;
    if (!call.ready() or c.len != v.len) return null;
    const wide = call.a().alloc(i64, v.len) catch return null;
    for (wide, c) |*w, n| w.* = n;
    capi.biblio_list_format_facet_counts(listOf(list), v.ptr, wide.ptr, v.len);
    const out = call.a().alloc(i32, v.len) catch return null;
    for (out, wide) |*o, w| o.* = int(w);
    return call.ints(out);
}

/// Core.nativeListSetNotBorrowed(list, indexes: LongArray): the "Not Borrowed" filter; empty turns it off.
export fn Java_com_rbrian_biblio_core_Core_nativeListSetNotBorrowed(env: JNIEnv, _: jclass, list: jlong, indexes: jarray) void {
    var call = Call.init(env);
    defer call.deinit();
    const ix = call.indexes(indexes);
    if (!call.ready()) return;
    capi.biblio_list_set_not_borrowed(listOf(list), ix.ptr, ix.len);
}

// MARK: Borrowed before

/// The core's index of what one login borrowed before (`biblio_borrowed_*`). Like a list, the
/// Kotlin side owns it and uses it from the main thread; history pages are fetched elsewhere
/// (`nativeHistoryPage`) and handed to `nativeBorrowedApplyPage`.
const Index = biblio.borrowed.Index;

fn indexOf(handle: jlong) *Index {
    return ptr(Index, handle);
}

export fn Java_com_rbrian_biblio_core_Core_nativeBorrowedNew(_: JNIEnv, _: jclass) jlong {
    const ix = capi.biblio_borrowed_index_new() orelse return 0;
    return handleFor(ix);
}

export fn Java_com_rbrian_biblio_core_Core_nativeBorrowedFree(_: JNIEnv, _: jclass, index: jlong) void {
    if (index != 0) capi.biblio_borrowed_index_free(indexOf(index));
}

/// Core.nativeBorrowedImport(index, bytes: ByteArray): Boolean — false if unreadable or from another version.
export fn Java_com_rbrian_biblio_core_Core_nativeBorrowedImport(env: JNIEnv, _: jclass, index: jlong, bytes: jarray) jboolean {
    var call = Call.init(env);
    defer call.deinit();
    const b = bytesFromJava(env, bytes, call.a()) orelse return 0;
    return @intFromBool(capi.biblio_borrowed_index_import(indexOf(index), b.ptr, b.len));
}

/// Core.nativeBorrowedExport(index): ByteArray? — the bytes to save.
export fn Java_com_rbrian_biblio_core_Core_nativeBorrowedExport(env: JNIEnv, _: jclass, index: jlong) jarray {
    var call = Call.init(env);
    defer call.deinit();
    var len: usize = 0;
    const data = capi.biblio_borrowed_index_export(indexOf(index), &len) orelse return null;
    defer biblio.biblio_free(data);
    return call.bytes(data[0..len]);
}

export fn Java_com_rbrian_biblio_core_Core_nativeBorrowedClear(_: JNIEnv, _: jclass, index: jlong) void {
    capi.biblio_borrowed_index_clear(indexOf(index));
}

/// Core.nativeBorrowedBeginSync(index): Int — the first page to fetch, or 0 if a sync is running.
export fn Java_com_rbrian_biblio_core_Core_nativeBorrowedBeginSync(_: JNIEnv, _: jclass, index: jlong) jint {
    return int(capi.biblio_borrowed_index_begin_sync(indexOf(index)));
}

/// Core.nativeBorrowedRebuild(index): Int — page 1, or 0 when a running sync starts over instead.
export fn Java_com_rbrian_biblio_core_Core_nativeBorrowedRebuild(_: JNIEnv, _: jclass, index: jlong) jint {
    return int(capi.biblio_borrowed_index_rebuild(indexOf(index)));
}

export fn Java_com_rbrian_biblio_core_Core_nativeBorrowedFail(_: JNIEnv, _: jclass, index: jlong) void {
    capi.biblio_borrowed_index_fail(indexOf(index));
}

/// Core.nativeBorrowedApplyPage(index, page, result): Int — hands the index a page from
/// `nativeHistoryPage`, which it frees; the next page to fetch, or 0 when done.
export fn Java_com_rbrian_biblio_core_Core_nativeBorrowedApplyPage(_: JNIEnv, _: jclass, index: jlong, page: jint, result: jlong) jint {
    const p = ptr(capi.ListPage, result);
    defer capi.free(@as(?*capi.ListPage, p));
    return int(capi.biblio_borrowed_index_apply_page(indexOf(index), page, p));
}

/// Core.nativeBorrowedProgress(index): IntArray — fetched, total, complete, syncing (the last two 0 or 1).
export fn Java_com_rbrian_biblio_core_Core_nativeBorrowedProgress(env: JNIEnv, _: jclass, index: jlong) jarray {
    var call = Call.init(env);
    defer call.deinit();
    const p = capi.biblio_borrowed_index_progress(indexOf(index));
    return call.ints(&.{ int(p.fetched), int(p.total), @intFromBool(p.complete), @intFromBool(p.syncing) });
}

export fn Java_com_rbrian_biblio_core_Core_nativeBorrowedGeneration(_: JNIEnv, _: jclass, index: jlong) jlong {
    return @bitCast(capi.biblio_borrowed_index_generation(indexOf(index)));
}

/// Core.nativeBorrowed(index, metadataId, format, title, author: String?): Borrowed? — null if
/// the patron didn't borrow it.
export fn Java_com_rbrian_biblio_core_Core_nativeBorrowed(env: JNIEnv, _: jclass, index: jlong, metadata_id: jstring, format: jstring, title: jstring, author: jstring) jobject {
    var call = Call.init(env);
    defer call.deinit();
    const id = call.str(metadata_id);
    const f = call.str(format);
    const t = call.str(title);
    const au = call.optStr(author);
    if (!call.ready()) return null;
    const b = capi.biblio_borrowed(indexOf(index), id, f, t, au);
    if (b.match == .none) return null;
    return call.borrowed(b);
}

/// Core.nativeHistoryPage(client: Long, page: Int): Long — a borrowing history page as the
/// core's own struct, for `nativeBorrowedApplyPage` (or `nativeFreePage`).
export fn Java_com_rbrian_biblio_core_Core_nativeHistoryPage(env: JNIEnv, _: jclass, client: jlong, page: jint) jlong {
    var call = Call.init(env);
    defer call.deinit();
    var out: ?*capi.ListPage = null;
    if (!call.check(capi.biblio_history(handleOf(client), page, null, &out, &call.err))) {
        capi.free(out);
        return 0;
    }
    return handleFor(out orelse return 0);
}

export fn Java_com_rbrian_biblio_core_Core_nativeFreePage(_: JNIEnv, _: jclass, result: jlong) void {
    if (result != 0) capi.free(@as(?*capi.ListPage, ptr(capi.ListPage, result)));
}

// MARK: Client operations

/// Core.nativeLogin(client: Long, force: Boolean): Patron
export fn Java_com_rbrian_biblio_core_Core_nativeLogin(env: JNIEnv, _: jclass, client: jlong, force: jboolean) jobject {
    var call = Call.init(env);
    defer call.deinit();
    return call.fetch(capi.biblio_login, .{ handleOf(client), force != 0 });
}

/// Core.nativePatron(client: Long): Patron? — the patron from the last sign-in.
export fn Java_com_rbrian_biblio_core_Core_nativePatron(env: JNIEnv, _: jclass, client: jlong) jobject {
    var call = Call.init(env);
    defer call.deinit();
    return call.fetch(capi.biblio_patron, .{handleOf(client)});
}

/// Core.nativeStatus(client: Long): FetchStatus? — the client's latest request, for the status bar.
export fn Java_com_rbrian_biblio_core_Core_nativeStatus(env: JNIEnv, _: jclass, client: jlong) jobject {
    var call = Call.init(env);
    defer call.deinit();
    var out: ?*capi.FetchStatus = null;
    if (!call.check(capi.biblio_status(handleOf(client), &out, &call.err))) return null;
    defer capi.free(out);
    const s = out orelse return null;
    var args = [_]jvalue{
        .{ .i = int(s.active) },
        .{ .l = call.optString(s.title) },
        .{ .l = call.optString(s.url) },
        .{ .j = std.math.cast(jlong, s.bytes) orelse std.math.maxInt(jlong) },
    };
    defer for ([_]usize{ 1, 2 }) |i| call.deleteLocal(args[i].l);
    return call.new(call.method("com/rbrian/biblio/core/FetchStatus", "<init>", "(ILjava/lang/String;Ljava/lang/String;J)V", false), &args);
}

/// Core.nativeSearch(client: Long, query: String, searchType: String?, filters: Array<String>,
/// page: Int, sort: String?, format: String?): ListPage — filters alternate keys and values.
export fn Java_com_rbrian_biblio_core_Core_nativeSearch(env: JNIEnv, _: jclass, client: jlong, query: jstring, search_type: jstring, filters: jarray, page: jint, sort: jstring, format: jstring) jobject {
    var call = Call.init(env);
    defer call.deinit();
    const pairs = call.pairs(filters);
    const q: capi.SearchQuery = .{
        .query = call.str(query),
        .search_type = call.optStr(search_type),
        .filters = pairs.ptr,
        .filter_count = pairs.len,
        .page = page,
        .sort = call.optStr(sort),
        .format = call.optStr(format),
    };
    return call.fetch(capi.biblio_search, .{ handleOf(client), &q });
}

/// Core.nativeHolds(client: Long, page: Int, sort: String?): ListPage
export fn Java_com_rbrian_biblio_core_Core_nativeHolds(env: JNIEnv, _: jclass, client: jlong, page: jint, sort: jstring) jobject {
    var call = Call.init(env);
    defer call.deinit();
    return call.fetch(capi.biblio_holds, .{ handleOf(client), page, call.optStr(sort) });
}

/// Core.nativeCheckouts(client: Long, page: Int, sort: String?): ListPage
export fn Java_com_rbrian_biblio_core_Core_nativeCheckouts(env: JNIEnv, _: jclass, client: jlong, page: jint, sort: jstring) jobject {
    var call = Call.init(env);
    defer call.deinit();
    return call.fetch(capi.biblio_checkouts, .{ handleOf(client), page, call.optStr(sort) });
}

/// Core.nativeHistory(client: Long, page: Int, sort: String?): ListPage
export fn Java_com_rbrian_biblio_core_Core_nativeHistory(env: JNIEnv, _: jclass, client: jlong, page: jint, sort: jstring) jobject {
    var call = Call.init(env);
    defer call.deinit();
    return call.fetch(capi.biblio_history, .{ handleOf(client), page, call.optStr(sort) });
}

/// Core.nativeAvailability(client: Long, metadataId: String): List<CopyAvailability>
export fn Java_com_rbrian_biblio_core_Core_nativeAvailability(env: JNIEnv, _: jclass, client: jlong, metadata_id: jstring) jobject {
    var call = Call.init(env);
    defer call.deinit();
    return call.fetch(capi.biblio_availability, .{ handleOf(client), call.str(metadata_id) });
}

/// Core.nativeDetails(client: Long, metadataId: String): DetailList
export fn Java_com_rbrian_biblio_core_Core_nativeDetails(env: JNIEnv, _: jclass, client: jlong, metadata_id: jstring) jobject {
    var call = Call.init(env);
    defer call.deinit();
    return call.fetch(capi.biblio_details, .{ handleOf(client), call.str(metadata_id) });
}

/// Core.nativeLocations(client: Long): List<Location>
export fn Java_com_rbrian_biblio_core_Core_nativeLocations(env: JNIEnv, _: jclass, client: jlong) jobject {
    var call = Call.init(env);
    defer call.deinit();
    return call.fetch(capi.biblio_locations, .{handleOf(client)});
}

/// Core.nativePlaceHold(client: Long, metadataId: String, materialType: String?, pickupBranch: String?)
export fn Java_com_rbrian_biblio_core_Core_nativePlaceHold(env: JNIEnv, _: jclass, client: jlong, metadata_id: jstring, material_type: jstring, pickup_branch: jstring) void {
    var call = Call.init(env);
    defer call.deinit();
    call.perform(capi.biblio_place_hold, .{ handleOf(client), call.str(metadata_id), call.optStr(material_type), call.optStr(pickup_branch) });
}

/// Core.nativeCancelHolds(client: Long, holds: Array<String>): List<Refusal> — holds alternate
/// id and metadataId; the result lists the holds the library declined to cancel.
export fn Java_com_rbrian_biblio_core_Core_nativeCancelHolds(env: JNIEnv, _: jclass, client: jlong, holds: jarray) jobject {
    var call = Call.init(env);
    defer call.deinit();
    const pairs = call.pairs(holds);
    const refs = call.a().alloc(capi.HoldRef, pairs.len) catch return null;
    for (refs, pairs) |*r, p| r.* = .{ .id = p.key, .metadata_id = p.value };
    return call.fetch(capi.biblio_cancel_holds, .{ handleOf(client), refs.ptr, refs.len });
}

/// Core.nativeSetPickup(client: Long, branchId: String)
export fn Java_com_rbrian_biblio_core_Core_nativeSetPickup(env: JNIEnv, _: jclass, client: jlong, branch_id: jstring) void {
    var call = Call.init(env);
    defer call.deinit();
    call.perform(capi.biblio_set_pickup, .{ handleOf(client), call.str(branch_id) });
}

/// Core.nativeSetLanguage(client: Long, code: String)
export fn Java_com_rbrian_biblio_core_Core_nativeSetLanguage(env: JNIEnv, _: jclass, client: jlong, code: jstring) void {
    var call = Call.init(env);
    defer call.deinit();
    call.perform(capi.biblio_set_language, .{ handleOf(client), call.str(code) });
}

/// Core.nativeSetBorrowingHistory(client: Long, enabled: Boolean)
export fn Java_com_rbrian_biblio_core_Core_nativeSetBorrowingHistory(env: JNIEnv, _: jclass, client: jlong, enabled: jboolean) void {
    var call = Call.init(env);
    defer call.deinit();
    call.perform(capi.biblio_set_borrowing_history, .{ handleOf(client), enabled != 0 });
}

/// Core.nativeChangeEmail(client: Long, email: String)
export fn Java_com_rbrian_biblio_core_Core_nativeChangeEmail(env: JNIEnv, _: jclass, client: jlong, email: jstring) void {
    var call = Call.init(env);
    defer call.deinit();
    call.perform(capi.biblio_change_email, .{ handleOf(client), call.str(email) });
}

/// Core.nativeChangePassword(client: Long, current: ByteArray, new: ByteArray) — UTF-8, which
/// the caller wipes afterward, as this wipes its copies.
export fn Java_com_rbrian_biblio_core_Core_nativeChangePassword(env: JNIEnv, _: jclass, client: jlong, current: jarray, new: jarray) void {
    var call = Call.init(env);
    defer call.deinit();
    const c = bytesFromJava(env, current, call.a());
    defer if (c) |p| std.crypto.secureZero(u8, p);
    const n = bytesFromJava(env, new, call.a());
    defer if (n) |p| std.crypto.secureZero(u8, p);
    if (c == null or n == null) call.reject(.out_of_memory);
    const empty: [:0]const u8 = "";
    call.perform(capi.biblio_change_password, .{ handleOf(client), (c orelse empty).ptr, (n orelse empty).ptr });
}

test "constructor signatures match the Kotlin models" {
    const S = "Ljava/lang/String;";
    const L = "Ljava/util/List;";
    const I = "Ljava/lang/Integer;";
    const expect = std.testing.expectEqualStrings;
    try expect("(" ++ S ++ S ++ S ++ L ++ S ++ S ++ S ++ S ++ S ++ S ++ S ++ S ++ "Z" ++ S ++ "IIII" ++ S ++ ")V", comptime constructor(capi.Bib));
    try expect("(" ++ S ++ S ++ S ++ I ++ S ++ S ++ S ++ S ++ "ZZ)V", comptime constructor(capi.Hold));
    try expect("(" ++ S ++ S ++ S ++ S ++ S ++ I ++ "ZZ)V", comptime constructor(capi.Checkout));
    try expect("(" ++ S ++ "Z" ++ I ++ S ++ ")V", comptime constructor(capi.AccountStatus));
    try expect("(" ++ S ++ "Lcom/rbrian/biblio/core/Bib;" ++ S ++ "ILcom/rbrian/biblio/core/Hold;Lcom/rbrian/biblio/core/Checkout;" ++
        "Lcom/rbrian/biblio/core/HistoryEntry;Lcom/rbrian/biblio/core/AccountStatus;)V", comptime constructor(capi.ListEntry));
    try expect("(" ++ L ++ "IIII" ++ L ++ L ++ S ++ ")V", comptime constructor(capi.ListPage));
    try expect("(" ++ S ++ S ++ S ++ "Z" ++ S ++ S ++ S ++ "Z" ++ S ++ ")V", comptime constructor(capi.Copy));
    try expect("(JJ" ++ S ++ S ++ S ++ S ++ S ++ "Ljava/lang/Boolean;" ++ S ++ ")V", comptime constructor(capi.Patron));
    try expect("(" ++ S ++ S ++ S ++ S ++ S ++ "Ljava/util/Map;" ++ L ++ L ++ ")V", comptime constructor(capi.LibraryInfo));
    try expect("(" ++ L ++ S ++ ")V", comptime constructor(capi.DirectoryPage));
    try expect("(" ++ S ++ "I)V", comptime constructor(capi.FacetValue));
    try expect("(" ++ S ++ L ++ ")V", comptime constructor(capi.Facet));
    try expect("(" ++ S ++ S ++ ")V", comptime constructor(capi.Refusal));
    try expect("(" ++ L ++ "I)V", comptime constructor(capi.DetailList));
}

/// A stand-in for the JVM that renders each object the shim builds as text, reading
/// constructor arguments by their signature.
const FakeJvm = struct {
    const Obj = struct { text: []const u8, items: std.ArrayList([]const u8) = .empty, is_list: bool = false };
    var arena: std.heap.ArenaAllocator = undefined;
    var table: [229]?*const anyopaque = @splat(null);
    var table_ptr: *const [229]?*const anyopaque = &table;

    fn a() std.mem.Allocator {
        return arena.allocator();
    }

    fn make(text: []const u8) *Obj {
        const o = a().create(Obj) catch unreachable;
        o.* = .{ .text = text };
        return o;
    }

    fn obj(p: ?*anyopaque) *Obj {
        return @ptrCast(@alignCast(p.?));
    }

    fn render(p: ?*anyopaque) []const u8 {
        const o = obj(p orelse return "null");
        if (o.items.items.len > 0 or o.is_list) return std.fmt.allocPrint(a(), "[{s}]", .{std.mem.join(a(), ", ", o.items.items) catch unreachable}) catch unreachable;
        return o.text;
    }

    fn findClass(_: JNIEnv, name: [*:0]const u8) callconv(.c) jclass {
        return make(std.mem.span(name));
    }
    fn same(_: JNIEnv, o: jobject) callconv(.c) jobject {
        return o;
    }
    fn delete(_: JNIEnv, _: jobject) callconv(.c) void {}
    fn getMethod(_: JNIEnv, cls: jclass, name: [*:0]const u8, sig: [*:0]const u8) callconv(.c) jmethodID {
        return make(std.fmt.allocPrint(a(), "{s} {s} {s}", .{ obj(cls).text, name, sig }) catch unreachable);
    }
    fn exceptionCheck(_: JNIEnv) callconv(.c) jboolean {
        return 0;
    }
    fn newString(_: JNIEnv, units: [*]const u16, len: jint) callconv(.c) jstring {
        return make(std.fmt.allocPrint(a(), "\"{s}\"", .{std.unicode.utf16LeToUtf8Alloc(a(), units[0..@intCast(len)]) catch unreachable}) catch unreachable);
    }
    fn newObject(_: JNIEnv, cls: jclass, mid: jmethodID, args: [*]const jvalue) callconv(.c) jobject {
        const class = std.fs.path.basename(obj(cls).text);
        const desc = obj(mid).text;
        const sig = desc[std.mem.indexOfScalar(u8, desc, '(').? + 1 .. std.mem.indexOfScalar(u8, desc, ')').?];
        if (std.mem.startsWith(u8, class, "ArrayList") or std.mem.startsWith(u8, class, "HashMap")) {
            const o = make(class);
            o.is_list = true;
            return o;
        }
        var out: std.ArrayList(u8) = .empty;
        out.print(a(), "{s}(", .{class}) catch unreachable;
        var i: usize = 0;
        var k: usize = 0;
        while (k < sig.len) : (i += 1) {
            if (i > 0) out.appendSlice(a(), ", ") catch unreachable;
            switch (sig[k]) {
                'Z' => out.print(a(), "{}", .{args[i].z != 0}) catch unreachable,
                'I' => out.print(a(), "{d}", .{args[i].i}) catch unreachable,
                'J' => out.print(a(), "{d}L", .{args[i].j}) catch unreachable,
                'L' => {
                    out.appendSlice(a(), render(args[i].l)) catch unreachable;
                    k = std.mem.indexOfScalarPos(u8, sig, k, ';').?;
                },
                else => unreachable,
            }
            k += 1;
        }
        out.append(a(), ')') catch unreachable;
        return make(out.items);
    }
    fn callStatic(_: JNIEnv, _: jclass, mid: jmethodID, args: [*]const jvalue) callconv(.c) jobject {
        const boolean = std.mem.indexOf(u8, obj(mid).text, "Boolean") != null;
        return make(if (boolean) (if (args[0].z != 0) "true" else "false") else std.fmt.allocPrint(a(), "{d}", .{args[0].i}) catch unreachable);
    }
    fn add(_: JNIEnv, list: jobject, _: jmethodID, args: [*]const jvalue) callconv(.c) jboolean {
        obj(list).items.append(a(), render(args[0].l)) catch unreachable;
        return 1;
    }
    fn put(_: JNIEnv, map_: jobject, _: jmethodID, args: [*]const jvalue) callconv(.c) jobject {
        obj(map_).items.append(a(), std.fmt.allocPrint(a(), "{s}={s}", .{ render(args[0].l), render(args[1].l) }) catch unreachable) catch unreachable;
        return null;
    }

    fn env() JNIEnv {
        arena = .init(std.testing.allocator);
        table[FindClass] = &findClass;
        table[NewGlobalRef] = &same;
        table[DeleteLocalRef] = &delete;
        table[GetMethodID] = &getMethod;
        table[GetStaticMethodID] = &getMethod;
        table[ExceptionCheck] = &exceptionCheck;
        table[NewString] = &newString;
        table[NewObjectA] = &newObject;
        table[CallStaticObjectMethodA] = &callStatic;
        table[CallBooleanMethodA] = &add;
        table[CallObjectMethodA] = &put;
        return @ptrCast(&table_ptr);
    }
};

test "builds Kotlin models from C structs" {
    var call = Call.init(FakeJvm.env());
    defer call.deinit();
    defer FakeJvm.arena.deinit();
    const authors = [_][*:0]const u8{"Herbert, Frank"};
    const hold: capi.Hold = .{ .id = "h1", .metadata_id = "m1", .status = "READY_FOR_PICKUP", .has_position = true, .position = 3, .pickup_location = "Main", .expiry_date = null, .pickup_by_date = null, .suspend_end_date = null, .can_cancel = true, .digital = false };
    const status: capi.AccountStatus = .{ .kind = "onHold", .ready = true, .has_position = false, .position = 0, .due = null };
    const entry: capi.ListEntry = .{
        .id = "e1",
        .kind = "hold",
        .server_index = 2,
        .hold = &hold,
        .checkout = null,
        .history = null,
        .account_status = &status,
        .bib = .{ .id = "b1", .title = "Dune 🏜", .subtitle = null, .authors = &authors, .authors_count = 1, .format = "BK", .publication_date = "1965", .edition = null, .call_number = null, .summary = null, .jacket_small = null, .jacket_large = null, .material_type = "PHYSICAL", .holdable = true, .status = null, .held_copies = 1, .available_copies = 0, .total_copies = 2, .on_order_copies = 0, .library_format = "BK" },
    };
    try std.testing.expectEqualStrings(
        "ListEntry(\"e1\", Bib(\"b1\", \"Dune 🏜\", null, [\"Herbert, Frank\"], \"BK\", \"1965\", null, null, null, null, null, \"PHYSICAL\", true, null, 1, 0, 2, 0, \"BK\"), " ++
            "\"hold\", 2, Hold(\"h1\", \"m1\", \"READY_FOR_PICKUP\", 3, \"Main\", null, null, null, true, false), null, null, AccountStatus(\"onHold\", true, null, null))",
        FakeJvm.render(call.object(entry)),
    );
    const patron: capi.Patron = .{ .owner = null, .user_id = 1234567890123, .account_id = 7, .name = "Pat", .email = null, .language = "en", .barcode = "2", .preferred_pickup = null, .has_borrowing_history_enabled = true, .borrowing_history_enabled = false, .first_name = "Pat" };
    try std.testing.expectEqualStrings("Patron(1234567890123L, 7L, \"Pat\", null, \"en\", \"2\", null, false, \"Pat\")", FakeJvm.render(call.object(patron)));
    const labels = [_]capi.Pair{.{ .key = "FORMAT.bk", .value = "Book" }};
    const none = [_][*:0]const u8{};
    const info: capi.LibraryInfo = .{ .owner = null, .subdomain = "wccls", .name = "WCCLS", .short_name = null, .primary_color = null, .website = null, .labels = &labels, .labels_count = 1, .languages = &none, .languages_count = 0, .users = &none, .users_count = 0 };
    try std.testing.expectEqualStrings("LibraryInfo(\"wccls\", \"WCCLS\", null, null, null, [\"FORMAT.bk\"=\"Book\"], [], [])", FakeJvm.render(call.object(info)));
    const match: capi.BorrowedResult = .{ .match = .other_format, .format = "DVD", .count = 2, .last_checkout = "2024-03-01", .last_returned = null };
    try std.testing.expectEqualStrings("Borrowed(false, \"DVD\", 2, \"2024-03-01\", null)", FakeJvm.render(call.borrowed(match)));
}
